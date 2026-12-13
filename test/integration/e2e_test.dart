// End-to-end run of the real SDK against a real adnek server: seeds an app site with installs, screens, a deep link
// campaign, events, a goal, a search, ecommerce, handled and fatal exceptions, an update, consent on/off, an offline
// queue and a batch of more than 50 events. Skipped unless ADNEK_E2E_URL is set:
//
//   ADNEK_E2E_URL=http://127.0.0.1:28080 ADNEK_E2E_SITE=1 flutter test test/integration/
//
// The site must be an app site with domain com.example.shop. The test checks that the collector accepts every
// request; the numbers adnek should show are listed in expectedTotals (verify them with /api/v1/query).

import 'dart:convert';
import 'dart:io';

import 'package:adnek_flutter/adnek_flutter.dart';
import 'package:adnek_flutter/src/context.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

final _url = (Platform.environment['ADNEK_E2E_URL'] ?? '').isEmpty ? null : Platform.environment['ADNEK_E2E_URL'];
final _site = int.tryParse(Platform.environment['ADNEK_E2E_SITE'] ?? '') ?? 1;

const pixel = AppContext(
  appId: 'com.example.shop',
  version: '1.2.0',
  build: '42',
  platform: 'android',
  os: 'Android',
  osVersion: '15',
  device: 'Pixel 8',
  deviceType: 'mobile',
  screen: '412x915',
  lang: 'de-DE',
);

final pixelUpdated = AppContext(
  appId: pixel.appId,
  version: '1.3.0',
  build: '50',
  platform: pixel.platform,
  os: pixel.os,
  osVersion: pixel.osVersion,
  device: pixel.device,
  deviceType: pixel.deviceType,
  screen: pixel.screen,
  lang: pixel.lang,
);

const iphone = AppContext(
  appId: 'com.example.shop',
  version: '1.3.0',
  build: '50',
  platform: 'ios',
  os: 'iOS',
  osVersion: '18.1',
  device: 'iPhone 15 Pro',
  deviceType: 'mobile',
  screen: '393x852',
  lang: 'en-US',
);

/// What adnek should report for the site after this run (cookieless launches count as visitors).
const expectedTotals = {
  'visits': 5, // launch 1, launch 2 (offline), launches 3 and 4 with consent, launch 4 after revoking, iPhone
  'visitors': 5,
  'installs': 2, // launch 1 (campaign newsletter / xmas), iPhone
  'updates': 1, // launch 3 (1.2.0 -> 1.3.0)
  'exceptions': 3, // handled (launch 1), fatal offline (launch 2), fatal (iPhone)
  'crashes': 2,
  'orders': 1,
  'scroll_item events': 55, // queued offline, sent as a batch of 50 and one of 8
};

/// Records every response, so the test can assert that the collector accepted each batch.
class _Recorder extends http.BaseClient {
  _Recorder(this.statuses, this.batchSizes, {this.offline = false});

  final List<int> statuses;
  final List<int> batchSizes;
  final bool offline;
  final _inner = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (offline) throw const SocketException('offline');
    if (request is http.Request) batchSizes.add((jsonDecode(request.body) as List<Object?>).length);
    final res = await _inner.send(request);
    statuses.add(res.statusCode);
    return res;
  }

  @override
  void close() => _inner.close();
}

class CheckoutError extends StateError {
  CheckoutError(super.message);
}

Never _checkout(String who) => throw CheckoutError('payment failed for $who, card 4111111111111111');
Never _crash() => throw const FormatException('Unexpected character in cart.json');

void main() {
  final statuses = <int>[];
  final batchSizes = <int>[];

  setUpAll(() => HttpOverrides.global = null); // real HTTP, also if a test binding installed its mock

  Future<Adnek> launch(
    AppContext ctx,
    SharedPreferences prefs, {
    DateTime Function()? now,
    bool offline = false,
  }) async {
    final a = Adnek.withDependencies(
      AdnekConfig(endpoint: _url!, siteId: _site, debug: true),
      client: _Recorder(statuses, batchSizes, offline: offline),
      prefs: prefs,
      context: ctx,
      now: now,
      observeLifecycle: false,
    );
    await a.start();
    return a;
  }

  test('the SDK seeds an app site end to end', () async {
    SharedPreferences.setMockInitialValues({});
    final pixelPrefs = await SharedPreferences.getInstance();

    // Launch 1: fresh install via a campaign deep link, cookieless.
    var a = await launch(pixel, pixelPrefs);
    a.trackDeepLink(
      Uri.parse('https://shop.example.com/sale?utm_source=newsletter&utm_medium=email&utm_campaign=xmas&ref=x'),
    );
    a.trackScreen('Home');
    a.trackScreen('Product Detail', path: 'products/detail');
    a.trackEvent('add_to_wishlist', value: 3, props: {'plan': 'pro', 'yearly': true});
    a.trackGoal(1, revenue: 10);
    a.trackSearch('red mug', category: 'Kitchen', count: 0);
    const mug = AdnekItem(sku: 'MUG-01', name: 'Stoneware mug', category: 'Kitchen', price: 14.9);
    a.trackProductView(mug);
    a.trackCartUpdate([const AdnekItem(sku: 'MUG-01', price: 14.9, quantity: 2)], total: 29.8);
    a.trackScreen('Checkout', path: 'checkout');
    a.trackOrder(
      orderId: 'A-10023',
      revenue: 34.7,
      subtotal: 29.8,
      tax: 4.76,
      shipping: 4.9,
      currency: 'EUR',
      items: [const AdnekItem(sku: 'MUG-01', name: 'Stoneware mug', category: 'Kitchen', price: 14.9, quantity: 2)],
    );
    try {
      _checkout('jane.doe@example.com');
    } catch (e, st) {
      a.trackException(e, st);
    }
    await a.flush();
    await a.dispose();
    expect(pixelPrefs.getStringList('adnek.queue'), isEmpty);

    // Launch 2, three hours ago and offline: screens, 55 events and a crash stay queued on the device.
    final earlier = DateTime.now().subtract(const Duration(hours: 3));
    a = await launch(pixel, pixelPrefs, now: () => earlier, offline: true);
    a.trackScreen('Home');
    for (var i = 0; i < 55; i++) {
      a.trackEvent('scroll_item', props: {'i': i});
    }
    a.trackScreen('Cart');
    try {
      _crash();
    } catch (e, st) {
      a.trackException(e, st, fatal: true);
    }
    await a.flush();
    await a.dispose();
    expect(pixelPrefs.getStringList('adnek.queue'), hasLength(58));

    // Launch 3: an update to 1.3.0. Start sends the offline queue (batches of 50 and 8); the user consents, so the
    // update goes out with the first screen under the install id.
    a = await launch(pixelUpdated, pixelPrefs);
    a.setConsent(true);
    a.setUserId('customer-4711');
    a.trackScreen('Home');
    a.trackScreen('Settings');
    await a.flush();
    await a.dispose();
    expect(pixelPrefs.getStringList('adnek.queue'), isEmpty);
    final installId = pixelPrefs.getString('adnek.vid');
    expect(installId, isNotNull);

    // Launch 4 keeps consent (same visitor and, within 30 minutes, the same visit), then the user revokes it.
    a = await launch(pixelUpdated, pixelPrefs);
    expect(a.visitorId, installId);
    a.trackScreen('Orders');
    await a.flush(); // sent with consent; events still queued when consent is revoked lose the install id
    a.setConsent(false);
    a.trackScreen('Profile');
    await a.flush();
    await a.dispose();
    expect(pixelPrefs.getStringList('adnek.queue'), isEmpty);
    expect(pixelPrefs.getString('adnek.vid'), isNull);

    // Another device: an iPhone install that crashes.
    SharedPreferences.setMockInitialValues({});
    final iphonePrefs = await SharedPreferences.getInstance();
    a = await launch(iphone, iphonePrefs);
    a.trackScreen('Home');
    try {
      _crash();
    } catch (e, st) {
      a.trackException(e, st, fatal: true);
    }
    await a.flush();
    await a.dispose();
    expect(iphonePrefs.getStringList('adnek.queue'), isEmpty);

    expect(statuses, isNotEmpty);
    expect(statuses, everyElement(202), reason: 'every batch accepted');
    expect(batchSizes.reduce((x, y) => x > y ? x : y), 50, reason: 'a full batch of 50 was sent');
  }, skip: _url == null ? 'set ADNEK_E2E_URL to run against a server' : false);
}
