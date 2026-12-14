// Decoded JSON in assertions.
// ignore_for_file: avoid_dynamic_calls

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adnek_flutter/adnek_flutter.dart';
import 'package:adnek_flutter/src/context.dart';
import 'package:adnek_flutter/src/queue.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const ctx = AppContext(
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<Map<String, dynamic>> sent;
  late List<http.Request> requests;
  final now = DateTime.utc(2026, 12, 13, 12);
  var clock = now;

  setUp(() {
    SharedPreferences.setMockInitialValues({'adnek.version': '1.2.0'}); // not a fresh install
    sent = [];
    requests = [];
    clock = now;
  });

  Adnek make({AdnekConfig? config, AppContext context = ctx, required SharedPreferences prefs}) {
    final a = Adnek.withDependencies(
      config ?? const AdnekConfig(endpoint: 'https://a.example/', siteId: 7),
      client: MockClient((req) async {
        requests.add(req);
        sent.addAll((jsonDecode(req.body) as List<dynamic>).cast<Map<String, dynamic>>());
        return http.Response('', 202);
      }),
      prefs: prefs,
      context: context,
      now: () => clock,
      observeLifecycle: false,
    );
    addTearDown(a.dispose);
    return a;
  }

  Future<Adnek> start({AdnekConfig? config, AppContext context = ctx}) async {
    final a = make(config: config, context: context, prefs: await SharedPreferences.getInstance());
    await a.start();
    return a;
  }

  test('a screen view is a pageview of the app URL with the context fields', () async {
    final a = await start();
    a.trackScreen('Order History');
    await a.flush();
    expect(requests.single.url.toString(), 'https://a.example/api/event');
    expect(
      requests.single.headers['user-agent'],
      'adnek-flutter/$sdkVersion (Android 15; Pixel 8) com.example.shop/1.2.0',
    );
    final e = sent.single;
    expect(e['site'], 7);
    expect(e['type'], 'pageview');
    expect(e['url'], 'app://com.example.shop/order-history');
    expect(e['title'], 'Order History');
    expect(e['ts'], now.millisecondsSinceEpoch);
    expect(e['screen'], '412x915');
    expect(e['lang'], 'de-DE');
    expect(e['app'], {
      'version': '1.2.0',
      'build': '42',
      'platform': 'android',
      'os': 'Android',
      'os_version': '15',
      'device': 'Pixel 8',
      'device_type': 'mobile',
      'sdk': 'flutter/$sdkVersion',
    });
    expect(e.containsKey('consent'), isFalse);
  });

  test('every event has a random UUID v4 eid, stored with it and unchanged on retries', () async {
    final uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
    final prefs = await SharedPreferences.getInstance();
    var attempts = 0;
    final eids = <List<Object?>>[];
    final a = Adnek.withDependencies(
      const AdnekConfig(endpoint: 'https://a.example', siteId: 7),
      client: MockClient((req) async {
        eids.add([for (final e in jsonDecode(req.body) as List<dynamic>) e['eid']]);
        return http.Response('', ++attempts == 1 ? 503 : 202); // the first attempt fails
      }),
      prefs: prefs,
      context: ctx,
      now: () => now,
      observeLifecycle: false,
    );
    addTearDown(a.dispose);
    await a.start();
    a
      ..trackEvent('one')
      ..trackEvent('two')
      ..didChangeAppLifecycleState(AppLifecycleState.paused); // writes the queue at once and sends
    final queued = prefs.getStringList('adnek.queue')!.map((s) => jsonDecode(s)['eid']).toList();
    expect(queued, everyElement(matches(uuid)));
    expect(queued.toSet().length, 2);
    await a.flush(); // 503 (shares the send started by the lifecycle change)
    await a.flush(); // retry
    expect(eids, [queued, queued]);
    expect(Adnek.uuid4(), isNot(Adnek.uuid4()));
  });

  test('events carry the current screen URL; explicit paths are slugged', () async {
    final a = await start();
    a
      ..trackScreen('Checkout', path: '/Checkout/Payment')
      ..trackEvent('pay', value: 9.5, props: {'method': 'card', 'bad key': 1});
    await a.flush();
    expect(sent[1]['url'], 'app://com.example.shop/checkout/payment');
    expect(sent[1]['name'], 'pay');
    expect(sent[1]['value'], 9.5);
    expect(sent[1]['props'], {'method': 'card'});
  });

  test('a deep link puts its campaign parameters on the next screen view only', () async {
    final a = await start();
    a
      ..trackDeepLink(Uri.parse('shop://open/product/1?utm_source=news&utm_campaign=xmas&token=secret'))
      ..trackScreen('Product')
      ..trackScreen('Cart');
    await a.flush();
    expect(sent[0]['url'], 'app://com.example.shop/product?utm_source=news&utm_campaign=xmas');
    expect(sent[1]['url'], 'app://com.example.shop/cart');
  });

  test('cookieless by default: per-launch vid in memory, nothing stored', () async {
    final a = await start();
    final prefs = await SharedPreferences.getInstance();
    expect(a.hasConsent, isFalse);
    expect(a.visitorId, matches(RegExp(r'^[0-9a-f]{16}$')));
    expect(prefs.getString('adnek.vid'), isNull);
    a
      ..setUserId('customer-1')
      ..trackEvent('x');
    await a.flush();
    expect(sent.single['vid'], a.visitorId);
    expect(sent.single.containsKey('uid'), isFalse, reason: 'user id only with consent');

    final b = await start();
    expect(b.visitorId, isNot(a.visitorId), reason: 'new id per launch');
  });

  test('consent persists a random install id; revoking deletes it, also for queued events', () async {
    final a = await start();
    final launchVid = a.visitorId;
    a
      ..setConsent(true)
      ..setUserId('customer-1')
      ..trackEvent('with_consent');
    final installId = a.visitorId;
    expect(installId, isNot(launchVid));
    expect((await SharedPreferences.getInstance()).getString('adnek.vid'), installId);
    a.setConsent(false); // before the queued event is sent
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('adnek.vid'), isNull);
    final stored = prefs.getStringList('adnek.queue')!.single; // rewritten on disk at once
    expect(stored, allOf(isNot(contains('customer-1')), isNot(contains(installId)), isNot(contains('"consent"'))));
    expect(jsonDecode(stored)['vid'], launchVid);
    await a.flush();
    final e = sent.firstWhere((e) => e['name'] == 'with_consent');
    expect(e['vid'], launchVid);
    expect(e.containsKey('consent'), isFalse);
    expect(e.containsKey('uid'), isFalse);

    a
      ..setConsent(true)
      ..trackEvent('again');
    await a.flush();
    expect(sent.last['consent'], isTrue);
    expect(sent.last['uid'], 'customer-1');
    expect(sent.last['vid'], isNot(installId), reason: 'a revoked id is never reused');
  });

  test('a later launch keeps consent and the install id', () async {
    SharedPreferences.setMockInitialValues({'adnek.version': '1.2.0', 'adnek.vid': '0123456789abcdef'});
    final a = await start();
    expect(a.hasConsent, isTrue);
    expect(a.visitorId, '0123456789abcdef');
  });

  test('opt-out clears the queue, stops tracking and is persisted', () async {
    final a = await start();
    a
      ..trackEvent('queued')
      ..setOptOut(true)
      ..trackEvent('ignored');
    await a.flush();
    expect(sent, isEmpty);
    final b = await start();
    expect(b.optedOut, isTrue);
    b
      ..setOptOut(false)
      ..trackEvent('back');
    await b.flush();
    expect(sent.single['name'], 'back');
  });

  test('app_install on the first launch, app_update with the previous version', () async {
    SharedPreferences.setMockInitialValues({});
    var a = await start();
    await a.flush();
    expect(sent.single['type'], 'app_install');

    sent.clear();
    a = await start(); // same version: nothing
    await a.flush();
    expect(sent, isEmpty);

    a = await start(
      context: const AppContext(appId: 'com.example.shop', version: '1.3.0'),
    );
    await a.flush();
    expect(sent.single['type'], 'app_update');
    expect(sent.single['props'], {'prev_version': '1.2.0'});
  });

  test('app_install waits for the first screen and shares its URL, campaign and consent', () async {
    SharedPreferences.setMockInitialValues({});
    final a = await start();
    a
      ..setConsent(true)
      ..trackDeepLink(Uri.parse('https://shop.example.com/sale?utm_source=news&utm_campaign=xmas'))
      ..trackScreen('Product');
    await a.flush();
    expect(sent.map((e) => e['type']), ['app_install', 'pageview']);
    expect(sent[0]['url'], 'app://com.example.shop/product?utm_source=news&utm_campaign=xmas');
    expect(sent[0]['url'], sent[1]['url']);
    expect(sent[0]['vid'], a.visitorId);
    expect(sent[0]['consent'], isTrue);
    expect(sent[0]['ts'], now.millisecondsSinceEpoch);
  });

  test('calls before start are kept with their own time', () async {
    final a = make(prefs: await SharedPreferences.getInstance())..trackEvent('early');
    await a.start();
    await a.flush();
    expect(sent.single['name'], 'early');
  });

  test('exceptions: type, scrubbed message, fatal flag, bounded stack', () async {
    final a = await start();
    a.trackException(
      StateError('login failed for jane@example.com, account 12345678'),
      StackTrace.fromString('#0 main (file:///app/main.dart:10:5)\n' * 2000),
      fatal: true,
    );
    await a.flush();
    final e = sent.single;
    expect(e['type'], 'exception');
    expect(e['name'], 'StateError');
    expect(e['props']['message'], 'Bad state: login failed for <email>, account <num>');
    expect(e['props']['fatal'], '1');
    expect(utf8.encode(e['stack'] as String).length, lessThanOrEqualTo(16 * 1024));
  });

  test('captureErrors reports and keeps the previous handlers', () async {
    final a = await start();
    Adnek.instance = a;
    addTearDown(() => Adnek.instance = null);
    final seen = <Object>[];
    final oldFlutter = FlutterError.onError;
    final oldPlatform = PlatformDispatcher.instance.onError;
    FlutterError.onError = (d) => seen.add(d.exception);
    PlatformDispatcher.instance.onError = (e, _) {
      seen.add(e);
      return true;
    };
    addTearDown(() {
      FlutterError.onError = oldFlutter;
      PlatformDispatcher.instance.onError = oldPlatform;
    });

    Adnek.captureErrors();
    FlutterError.onError!(FlutterErrorDetails(exception: Exception('build')));
    expect(PlatformDispatcher.instance.onError!(ArgumentError('async'), StackTrace.current), isTrue);
    await a.flush();
    expect(seen.length, 2);
    expect(sent.map((e) => e['props']['fatal']), ['0', '1']);
  });

  test('invalid calls are dropped instead of failing a batch', () async {
    final a = await start();
    a
      ..trackEvent('  ')
      ..trackGoal(0)
      ..trackOutlink('not a url')
      ..trackSearch('')
      ..trackProductView(const AdnekItem(sku: ''))
      ..trackCartUpdate([const AdnekItem(sku: 'A', quantity: 0)], total: 1)
      ..trackOrder(orderId: 'A-1', revenue: -1)
      ..trackOrder(orderId: 'A-1', revenue: 1, currency: 'euro')
      ..trackEvent('nan', value: double.nan);
    await a.flush();
    expect(sent.single['name'], 'nan');
    expect(sent.single.containsKey('value'), isFalse);
  });

  test('goal, search, outlink, download, content and ecommerce use the collector fields', () async {
    final a = await start();
    a
      ..trackGoal(3, revenue: 10)
      ..trackSearch('red mug', category: 'Kitchen', count: 0)
      ..trackOutlink('https://example.org/')
      ..trackDownload('https://example.org/a.pdf')
      ..trackContentImpression('Hero', piece: 'sale.png')
      ..trackContentInteraction('Hero', target: 'https://example.org/sale')
      ..trackProductView(const AdnekItem(sku: 'MUG-01', name: 'Mug', category: 'Kitchen', price: 14.9, quantity: 3))
      ..trackCartUpdate([const AdnekItem(sku: 'MUG-01', price: 14.9, quantity: 2)], total: 29.8)
      ..trackOrder(
        orderId: 'A-1',
        revenue: 34.7,
        tax: 4.76,
        currency: 'EUR',
        items: [const AdnekItem(sku: 'MUG-01', price: 14.9, quantity: 2)],
      );
    await a.flush();
    Map<String, dynamic> strip(Map<String, dynamic> e) => Map.of(e)
      ..removeWhere((k, _) => const {'site', 'url', 'ts', 'sent', 'eid', 'vid', 'app', 'screen', 'lang'}.contains(k));
    const line = {'sku': 'MUG-01', 'price': 14.9, 'quantity': 2};
    expect(sent.map(strip).toList(), [
      {'type': 'event', 'name': 'goal:3', 'value': 10},
      {
        'type': 'search',
        'props': {'search': 'red mug', 'search_cat': 'Kitchen', 'search_count': '0'},
      },
      {'type': 'outlink', 'name': 'https://example.org/'},
      {'type': 'download', 'name': 'https://example.org/a.pdf'},
      {
        'type': 'content_impression',
        'props': {'content_name': 'Hero', 'content_piece': 'sale.png'},
      },
      {
        'type': 'content_interaction',
        'props': {'content_name': 'Hero', 'content_target': 'https://example.org/sale'},
      },
      {
        'type': 'product_view',
        'items': [
          {'sku': 'MUG-01', 'name': 'Mug', 'category': 'Kitchen', 'price': 14.9},
        ],
      },
      {
        'type': 'cart_update',
        'items': [line],
        'revenue': 29.8,
      },
      {
        'type': 'order',
        'order_id': 'A-1',
        'revenue': 34.7,
        'tax': 4.76,
        'currency': 'EUR',
        'items': [line],
      },
    ]);
  });

  test('dry run sends nothing, not even events queued by an earlier launch, and keeps them', () async {
    final old = jsonEncode({'site': 7, 'type': 'event', 'name': 'old', 'ts': now.millisecondsSinceEpoch});
    SharedPreferences.setMockInitialValues({
      'adnek.version': '1.2.0',
      'adnek.queue': [old],
    });
    final a = await start(config: const AdnekConfig(endpoint: 'https://a.example', siteId: 7, dryRun: true));
    a
      ..trackEvent('x')
      ..didChangeAppLifecycleState(AppLifecycleState.paused);
    await a.flush();
    expect(requests, isEmpty);
    expect((await SharedPreferences.getInstance()).getStringList('adnek.queue'), [old]);
  });

  test('dry run writes nothing to storage: no version marker, install id or opt-out', () async {
    SharedPreferences.setMockInitialValues({});
    final a = await start(config: const AdnekConfig(endpoint: 'https://a.example', siteId: 7, dryRun: true));
    a
      ..setConsent(true)
      ..setOptOut(true)
      ..trackEvent('x')
      ..didChangeAppLifecycleState(AppLifecycleState.paused);
    await a.flush();
    await Future<void>.delayed(Duration.zero);
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
  });

  test('failed storage writes are logged, never thrown, so captureErrors cannot loop', () async {
    final a = make(prefs: FailingPrefs());
    await a.start();
    a
      ..setConsent(true)
      ..setOptOut(false)
      ..trackEvent('x')
      ..trackException(StateError('boom'), null, fatal: true)
      ..didChangeAppLifecycleState(AppLifecycleState.paused);
    await a.flush();
    await pumpEventQueue(); // an uncaught write error would fail the test here
    expect(sent.map((e) => e['type']), ['app_install', 'event', 'exception']);
  });

  test('an error raised while reporting an error is not reported', () async {
    final a = await start();
    a.trackException(Reentrant(a), null);
    await a.flush();
    expect(sent.map((e) => e['props']['message']), ['outer']);
  });

  test('at most 5 exceptions per type and minute', () async {
    final a = await start();
    for (var i = 0; i < 7; i++) {
      a.trackException(StateError('x'), null);
    }
    a.trackException(ArgumentError('y'), null);
    clock = clock.add(const Duration(minutes: 1));
    a.trackException(StateError('z'), null);
    await a.flush();
    expect(sent.map((e) => e['name']), [...List.filled(5, 'StateError'), 'ArgumentError', 'StateError']);
  });

  test('unusable storage: start completes and events are sent from memory', () async {
    SharedPreferences.setMockInitialValues({'adnek.optout': 'not a bool'}); // getBool throws
    final a = await start();
    a.trackEvent('x');
    await a.flush();
    expect(sent.single['name'], 'x');
    expect((await SharedPreferences.getInstance()).getStringList('adnek.queue'), isNull);
  });

  test('init sets Adnek.instance at once; calls before ready are kept', () async {
    SharedPreferences.setMockInitialValues({});
    final ready = Adnek.init(const AdnekConfig(endpoint: 'https://a.example', siteId: 1, dryRun: true));
    final a = Adnek.instance..trackEvent('early');
    expect(await ready, same(a));
    await a.dispose();
  });

  test('a disposed instance ignores its send in flight and never writes its queue again', () async {
    final prefs = await SharedPreferences.getInstance();
    final gate = Completer<http.Response>();
    final a = Adnek.withDependencies(
      const AdnekConfig(endpoint: 'https://a.example', siteId: 7),
      client: MockClient((_) => gate.future),
      prefs: prefs,
      context: ctx,
      now: () => now,
      observeLifecycle: false,
    );
    await a.start();
    a.trackEvent('old');
    final sending = a.flush();
    await pumpEventQueue();
    await a.dispose(); // writes the queue one last time
    expect(prefs.getStringList('adnek.queue'), hasLength(1));
    gate.complete(http.Response('', 202));
    await sending;
    await Future<void>.delayed(EventQueue.writeDelay * 1.5);
    expect(prefs.getStringList('adnek.queue'), hasLength(1), reason: 'the sent event stays for the next instance');
  });

  test('a deep link with malformed percent-encoding is ignored', () async {
    final a = await start();
    a
      ..trackDeepLink(Uri.parse('shop://open?utm_source=%FF'))
      ..trackScreen('Home');
    await a.flush();
    expect(sent.single['url'], 'app://com.example.shop/home');
  });

  test('a dimension goes with every later event until cleared; own props win', () async {
    final a = await start();
    a
      ..setDimension('plan', ' pro ')
      ..setDimension('bad key', 'x')
      ..trackScreen('Home')
      ..trackEvent('signup', props: {'plan': 'trial'})
      ..trackEvent('many', props: {for (var i = 1; i <= 30; i++) 'k$i': i})
      ..setDimension('plan', null)
      ..trackEvent('after');
    await a.flush();
    expect(sent[0]['props'], {'plan': 'pro'});
    expect(sent[1]['props'], {'plan': 'trial'});
    expect((sent[2]['props'] as Map).containsKey('plan'), isFalse); // at most 30 props
    expect(sent[3].containsKey('props'), isFalse);
  });

  test('webViewUrl carries the consented id only', () async {
    final a = await start();
    final page = Uri.parse('https://shop.example/a?x=a%20b&adnek_xd=old#top');
    expect(a.webViewUrl(page).toString(), 'https://shop.example/a?x=a%20b#top');
    a.setConsent(true);
    final seconds = (clock.millisecondsSinceEpoch ~/ 1000).toRadixString(36);
    expect(a.webViewUrl(page).toString(), 'https://shop.example/a?x=a%20b&adnek_xd=${a.visitorId}.$seconds#top');
    expect(a.webViewUrl(Uri.parse('mailto:a@example.com')).toString(), 'mailto:a@example.com');
    a.setOptOut(true);
    expect(a.webViewUrl(Uri.parse('https://shop.example/')).toString(), 'https://shop.example/');
  });

  test('default app id: the page host on the web, else the package name; the user agent always has " ("', () {
    expect(AppContext.defaultAppId('com.example.shop', web: false), 'com.example.shop');
    expect(AppContext.defaultAppId('my_app', web: true, host: 'shop.example.com'), 'shop.example.com');
    expect(AppContext.defaultAppId('', web: false), 'app');
    expect(
      const AppContext(appId: 'com.example.shop', version: '1.0').userAgent,
      'adnek-flutter/$sdkVersion (unknown) com.example.shop/1.0',
    );
  });

  test('the endpoint must be HTTPS except local hosts in debug', () {
    Adnek create(String e) => Adnek.withDependencies(
      AdnekConfig(endpoint: e, siteId: 1),
      client: MockClient((_) async => http.Response('', 202)),
    );
    expect(() => create('http://analytics.example.com'), throwsArgumentError);
    expect(() => create('ftp://x'), throwsArgumentError);
    expect(() => create('not a url'), throwsArgumentError);
    create('http://10.0.2.2:8080'); // tests run in debug mode
    create('https://example.com/adnek/');
  });

  test('sdkVersion matches pubspec.yaml', () {
    final version = RegExp(r'^version: (\S+)', multiLine: true).firstMatch(File('pubspec.yaml').readAsStringSync())!;
    expect(sdkVersion, version.group(1));
  });
}

/// shared_preferences with nothing stored whose writes fail (storage full, blocked in the browser).
class FailingPrefs implements SharedPreferences {
  @override
  Object? noSuchMethod(Invocation i) => const {#getBool, #getString, #getStringList}.contains(i.memberName)
      ? null
      : Future<bool>.error(StateError('storage full'));
}

/// An error whose message reports another error.
class Reentrant {
  Reentrant(this.adnek);
  final Adnek adnek;

  @override
  String toString() {
    adnek.trackException(StateError('inner'), null);
    return 'outer';
  }
}
