# adnek_flutter

Privacy-first app analytics for Flutter, for [adnek](https://adnek.com): screen views, events, goals, ecommerce, deep
link campaigns, installs and updates, and crash reports. Cookieless by default, no advertising id, no fingerprinting.
Pure Dart: iOS, Android, web, macOS, Windows and Linux from one code base.

## Install

Requires Flutter 3.38.1 or later (Dart 3.10). Works on iOS, Android, web, macOS, Windows and Linux.

```sh
flutter pub add adnek_flutter
```

Until the package is on pub.dev, use the Git repository:

```yaml
dependencies:
  adnek_flutter:
    git:
      url: https://github.com/adnek-com/adnek-flutter
      ref: v0.1.1
```

In adnek, add a site with the **App** profile and list your app id (iOS bundle id, Android package name) as its
domain/hosts.

The app id is the host of every screen URL (`app://<app id>/…`), and adnek drops events (still answering `202`) whose
app id is not one of the site's hosts. Defaults per platform:

| Platform | Default app id | What to do |
|---|---|---|
| iOS, Android, macOS | bundle id / package name | list it as the site's domain or an allowed host |
| Web | the page's host (`Uri.base.host`, e.g. `shop.example.com`) | add that host under Settings › Privacy › Allowed hosts |
| Windows, Linux | the Dart package name (e.g. `my_app`), not a real app id | set `appId` (the SDK logs a warning otherwise) |

Set `AdnekConfig(appId: 'com.example.shop', …)` to use one id on every platform.

## Quick start

```dart
import 'package:adnek_flutter/adnek_flutter.dart';
import 'package:flutter/material.dart';

Future<void> main() async {
  await Adnek.init(const AdnekConfig(endpoint: 'https://analytics.example.com', siteId: 1));
  Adnek.captureErrors(); // optional: crash reports
  runApp(MaterialApp(
    navigatorObservers: [AdnekNavigatorObserver()], // a screen view per named route
    routes: {'/': (_) => const HomeScreen()},
  ));
}

// Anywhere:
Adnek.instance.trackEvent('signup', props: {'plan': 'pro'});
```

`endpoint` is the origin of your adnek instance (the SDK posts to `<endpoint>/api/event`) and must be HTTPS. In debug
builds `http://localhost`, `http://127.0.0.1` and `http://10.0.2.2` (Android emulator) are allowed too.

Events are queued on the device and sent in batches: every 30 seconds, as soon as 20 are waiting, and when the app goes
to the background. If the device storage cannot be used (e.g. blocked in the browser), events are kept in memory for
the launch instead. Each request also carries the device time at sending (`sent`), so adnek corrects the event times
of devices whose clock is wrong.
Platform note: unlike the Android, iOS and React Native SDKs it does not send as soon as the network returns (that
needs a native plugin, which comes later); the next 30-second send or app start picks the queue up.

## Screens

```dart
Adnek.instance.trackScreen('Order History');                       // app://<app id>/order-history
Adnek.instance.trackScreen('Payment', path: 'checkout/payment');   // app://<app id>/checkout/payment
```

A screen view is a pageview of `app://<app id>/<path>` with the screen name as title, so all page reports, funnels
and segments work for screens. Without `path`, the name becomes the path (lower case, other characters than letters,
digits, `.`, `_` and `-` replaced by `-`).

`AdnekNavigatorObserver` tracks a screen whenever a route becomes visible (push, replace, and the page uncovered by
a pop). The screen name is the route name (`RouteSettings.name`); routes without a name are skipped. Dialogs, bottom
sheets and menus are ignored unless you pass `trackPopups: true`. Use `nameExtractor` for other names:

```dart
AdnekNavigatorObserver(nameExtractor: (settings) => settings.name == '/' ? 'Home' : settings.name)
```

### go_router

Give your routes a `name` and pass the observer to the router (and to every `ShellRoute` whose pages you want
tracked, since shells have their own navigator):

```dart
final router = GoRouter(
  observers: [AdnekNavigatorObserver()],
  routes: [
    GoRoute(path: '/', name: 'Home', builder: (c, s) => const HomeScreen()),
    GoRoute(path: '/product/:id', name: 'Product', builder: (c, s) => ProductScreen(id: s.pathParameters['id']!)),
  ],
);
```

## Events, goals, search, links, content

```dart
final adnek = Adnek.instance;
adnek.trackEvent('purchase_click', value: 49.9, props: {'plan': 'pro', 'yearly': true});
adnek.trackGoal(3, revenue: 10);                                   // a goal of type "manual" (id from adnek)
adnek.trackSearch('red mug', category: 'Kitchen', count: 0);       // 0 results: listed under "No results"
adnek.trackOutlink('https://example.org/');
adnek.trackDownload('https://example.org/catalog.pdf');
adnek.trackContentImpression('Hero banner', piece: 'winter-sale.png', target: 'https://example.org/sale');
adnek.trackContentInteraction('Hero banner', piece: 'winter-sale.png');
```

Event names have 1–200 characters. Props: up to 30, keys `[A-Za-z0-9_.-]{1,64}`, values become strings of at most 256
characters; invalid props are dropped. Never put personal data (e-mail addresses, names) into names or props.
A call that breaks a rule (empty name, negative price, …) is dropped and logged, so it never fails a batch.

**Custom dimensions.** `Adnek.instance.setDimension('plan', 'pro')` adds the prop `plan=pro` to every event from then
on (screens, events, installs …), `setDimension('plan', null)` removes it. Name the key in adnek under Settings ›
Custom dimensions: scope *action* reports each event's value, scope *visit* the visit's first value. Same key rules
as props; held in memory only, so set it again at each app start; an event's own props win.

## Web views

To continue the app's visitor on your website in a web view (one visitor, not two), load the page through
`webViewUrl`. It adds `adnek_xd=<install id>.<time>`, the hand-off of adnek's cross-domain linking:

```dart
controller.loadRequest(Adnek.instance.webViewUrl(Uri.parse('https://shop.example.com/help'))); // webview_flutter
```

Only with consent (`setConsent(true)`); otherwise the URL comes back unchanged. The id is valid for 2 minutes, so
call it right before loading. The page needs the tracker with `data-cross-domain` and the visitor's consent there.

## Ecommerce

Amounts are in the site currency.

```dart
const mug = AdnekItem(sku: 'MUG-01', name: 'Stoneware mug', category: 'Kitchen', price: 14.9);

adnek.trackProductView(mug);
adnek.trackCartUpdate([const AdnekItem(sku: 'MUG-01', price: 14.9, quantity: 2)], total: 29.8); // the whole cart
adnek.trackOrder(
  orderId: 'A-10023', revenue: 34.7, subtotal: 29.8, tax: 4.76, shipping: 4.9, currency: 'EUR',
  items: [const AdnekItem(sku: 'MUG-01', name: 'Stoneware mug', price: 14.9, quantity: 2)],
);
```

## Deep links and campaigns

Pass the link that opened the app; the next screen view carries its `utm_*`, `mtm_*` and `pk_*` parameters, so the visit
is attributed to the campaign. Other parameters are not sent.

```dart
Adnek.instance.trackDeepLink(Uri.parse('https://example.com/sale?utm_source=newsletter&utm_campaign=xmas'));
```

Pass the link that launched the app **before `runApp`**: `AdnekNavigatorObserver` tracks the first route as soon as
the app builds, and that first screen carries the campaign and the install. A link set later only reaches the next
screen, and the install loses its campaign. With [app_links](https://pub.dev/packages/app_links):

```dart
Future<void> main() async {
  await Adnek.init(const AdnekConfig(endpoint: 'https://analytics.example.com', siteId: 1));
  final appLinks = AppLinks();
  final initial = await appLinks.getInitialLink(); // the link that launched the app, if any
  if (initial != null) Adnek.instance.trackDeepLink(initial);
  appLinks.uriLinkStream.listen(Adnek.instance.trackDeepLink); // links opened while the app runs
  runApp(const MyApp());
}
```

A link with malformed percent-encoding is ignored (logged with `debug: true`).

## Installs and updates

The first launch with the SDK sends `app_install`, the first launch of a new version `app_update` (with the previous
version). Both go out with the first event of the launch and take its screen, so an install via a deep link counts for
the link's campaign (call `trackDeepLink` before the first `trackScreen`). Note: adding the SDK to an app that is
already installed counts that first launch as an install.

## Errors and crashes

```dart
try {
  await checkout();
} catch (e, st) {
  Adnek.instance.trackException(e, st);              // handled
}
```

`Adnek.captureErrors()` reports what you would otherwise only see in the console: errors the framework caught
(`FlutterError.onError`, non-fatal) and uncaught errors (`PlatformDispatcher.instance.onError`, fatal). Existing
handlers keep running, so it works next to other crash reporters. Fatal errors are sent at once (unless the server
asked the SDK to wait). At most 5 errors per type and minute are reported, and an error raised while reporting an
error is not reported, so a failing error path cannot flood adnek.
Platform note: only Dart errors are captured. Native crashes (Java/Kotlin, Objective-C/Swift, signals) need a native
plugin; the Android and iOS SDKs capture them.

Errors from your own zones can be reported with `runZonedGuarded`:

```dart
void main() {
  runZonedGuarded(() async {
    await Adnek.init(const AdnekConfig(endpoint: 'https://analytics.example.com', siteId: 1));
    Adnek.captureErrors();
    runApp(const MyApp());
  }, (error, stack) => Adnek.instance.trackException(error, stack, fatal: true));
}
```

What is sent: the error type, the message (at most 256 characters) and the stack trace (at most 16 KiB). E-mail
addresses and runs of 7 or more digits are replaced before sending (the server scrubs again).

## Consent and GDPR

By default the SDK is cookieless: it sends a random visitor id that lives in memory for one app launch only and is never
stored. adnek turns it into a daily hash on the server, so visitors cannot be followed across days. Nothing is stored
on the device that identifies the user, so no consent banner is needed for this mode in most setups (check with your
privacy counsel).

```dart
Adnek.instance.setConsent(true);   // user agreed: a random install id is stored and sent with `consent: true`
Adnek.instance.setConsent(false);  // withdrawn: the install id is deleted and removed from queued events at once
Adnek.instance.setOptOut(true);    // nothing is tracked or sent, the queue is deleted; persisted
Adnek.instance.setUserId('customer-4711'); // only sent with consent; adnek stores a keyed hash, never the id
```

Call `setUserId` after sign-in (and at app start when signed in), `setUserId(null)` after sign-out. The SDK keeps it
in memory and, with consent, in the queued events until they are sent (see below). The SDK never reads an advertising
id, the IP address (the server anonymises it) or device identifiers.

### What is stored on the device

In shared_preferences (`adnek.*` keys):

| Key | Content | When |
|---|---|---|
| `adnek.queue` | Events not sent yet, exactly as they will be sent (at most 1000 and about 500 KB; older than 24 h dropped). With consent each event holds the install id (`vid`), `consent: true` and the user id (`uid`) as set by `setUserId`; without consent only the per-launch id. `setConsent(false)` rewrites the stored events at once: `uid` and `consent` removed, `vid` replaced by the per-launch id | always, until sent |
| `adnek.version` | The app version of the last launch (install/update detection) | always |
| `adnek.optout` | `true` after `setOptOut(true)` | after an opt-out choice |
| `adnek.vid` | Random install id | only with consent |

### What is sent with every event

App version and build, platform, OS and version, device model, device type (mobile, tablet, desktop, tv), logical
screen size, locale, SDK version, the client time, and a user agent of the form
`adnek-flutter/0.1.1 (Android 15; Pixel 8) com.example.app/1.2.0` (on the web the browser's own).
Platform note: the network type (`app.network_type`: wifi, cellular, …), which the Android, iOS and React Native
SDKs send, is missing here: reading it needs a native plugin, which comes later.

## Troubleshooting

- **Nothing arrives.** Init with `debug: true` and watch the log (DevTools logging view or the console, name
  `adnek`): every queued event and every response is logged. `dryRun: true` logs events without sending them.
- **Send now.** `await Adnek.instance.flush();` sends the queue immediately, e.g. before a test assertion.
- **`400` in the log.** The site id is wrong or the site is not an app site.
- **`202` but no data.** The event was filtered on purpose: the app id (`app://<app id>/…`) is not one of the site's
  hosts (see the app id table under Install; on the web add the page's host, on Windows and Linux set `appId`), or
  the site's exclusion lists matched.
- **An event counted twice.** Each event carries a random id (`eid`), so a retry after a timeout is stored once. In
  cookieless mode the visitor id changes at the site's midnight, so a retry that crosses it can count twice.
- **Misuse warnings.** Invalid calls (empty names, bad amounts, non-http links) are always logged with level warning.

## Licence

MIT, see [LICENSE](LICENSE).
