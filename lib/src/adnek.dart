import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'config.dart';
import 'context.dart';
import 'dispatcher.dart';
import 'limits.dart';
import 'queue.dart';

/// adnek app analytics. Call [Adnek.init] once in `main()`, then use [Adnek.instance].
///
/// Privacy by default: without [setConsent] the visitor id is random per app launch and held in memory only.
/// Nothing is sent after [setOptOut].
class Adnek with WidgetsBindingObserver {
  /// An instance with replaceable dependencies, for tests. Apps use [init].
  @visibleForTesting
  Adnek.withDependencies(
    this.config, {
    http.Client? client,
    SharedPreferences? prefs,
    AppContext? context,
    DateTime Function()? now,
    Random? random,
    this.observeLifecycle = true,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null,
       _prefs = prefs,
       _ctx = context,
       _now = now ?? DateTime.now,
       _random = random ?? Random(),
       _url = _eventUrl(config.endpoint),
       _launchVid = _randomHex(Random.secure());

  static Adnek? _instance;

  /// The instance created by [init].
  static Adnek get instance =>
      _instance ?? (throw StateError('adnek: call Adnek.init(AdnekConfig(...)) before using Adnek.instance'));

  @visibleForTesting
  static set instance(Adnek? value) => _instance = value;

  /// Starts the SDK and makes it [instance] at once. Calls made before the returned future completes are kept and
  /// sent. Throws an [ArgumentError] for an endpoint that is not HTTPS (see [AdnekConfig.endpoint]); without usable
  /// storage the SDK keeps events in memory instead of failing.
  static Future<Adnek> init(AdnekConfig config) async {
    WidgetsFlutterBinding.ensureInitialized();
    final previous = _instance;
    final a = _instance = Adnek.withDependencies(config);
    await previous?.dispose();
    await a.start();
    return a;
  }

  static const _optOutKey = 'adnek.optout';
  static const _installIdKey = 'adnek.vid';
  static const _versionKey = 'adnek.version';

  /// Queued events are sent at least this often, and as soon as [flushAt] are queued.
  static const flushInterval = Duration(seconds: 30);

  /// See [flushInterval].
  static const flushAt = 20;

  /// The settings passed to [init].
  final AdnekConfig config;

  /// Whether app lifecycle changes trigger sends (off in tests).
  final bool observeLifecycle;

  final http.Client _client;
  final bool _ownsClient;
  final DateTime Function() _now;
  final Random _random;
  final Uri _url;
  final String _launchVid;

  SharedPreferences? _prefs; // null when storage is unusable: in memory only
  AppContext? _ctx;
  late EventQueue _queue;
  late final Dispatcher _dispatcher;
  Timer? _timer;

  bool _ready = false;
  final _readyCompleter = Completer<void>();
  final _pending = <void Function()>[];

  bool _optOut = false;
  String? _installId; // set = consent given
  String? _userId;
  String _screenUrl = '';
  String? _campaign; // query of the last deep link, for the next screen view
  final _dimensions = <String, String>{}; // props added to every event (setDimension)

  /// Loads stored state and starts sending. [init] calls it.
  @visibleForTesting
  Future<void> start() async {
    final ctx = _ctx ??= await AppContext.load(appId: config.appId);
    String? prev;
    try {
      final prefs = _prefs ??= await SharedPreferences.getInstance();
      _optOut = prefs.getBool(_optOutKey) ?? false;
      _installId = prefs.getString(_installIdKey);
      prev = prefs.getString(_versionKey);
      _queue = EventQueue(config.dryRun ? null : prefs, log: _log); // a dry run neither sends nor touches the queue
    } catch (e) {
      _warn('storage unusable, events are kept in memory for this launch only: $e');
      _prefs = null;
      prev = ctx.version; // unknown: no install or update event
      _queue = EventQueue(null);
    }
    final platform = defaultTargetPlatform;
    if (config.appId == null && !kIsWeb && (platform == TargetPlatform.windows || platform == TargetPlatform.linux)) {
      _warn('set AdnekConfig.appId: on ${platform.name} the default is the package name "${ctx.appId}"');
    }
    _screenUrl = 'app://${ctx.appId}/';
    _dispatcher = Dispatcher(
      queue: _queue,
      client: _client,
      url: _url,
      headers: {'content-type': 'application/json', if (!kIsWeb) 'user-agent': ctx.userAgent},
      log: _log,
      now: _now,
      random: _random,
    );
    if (_optOut) _queue.clear();

    _ready = true;
    final ts = _now().millisecondsSinceEpoch;
    if (prev == null) {
      _launch = (type: 'app_install', fields: const {}, ts: ts);
    } else if (prev != ctx.version) {
      _launch = (
        type: 'app_update',
        fields: {
          'props': {'prev_version': clip(prev, maxPropValue)},
        },
        ts: ts,
      );
    }
    if (prev != ctx.version) _store((p) => p.setString(_versionKey, ctx.version));
    for (final f in _pending) {
      f();
    }
    _pending.clear();

    _timer = Timer.periodic(flushInterval, (_) {
      _releaseLaunch();
      _dispatcher.flush();
    });
    if (observeLifecycle) WidgetsBinding.instance.addObserver(this);
    _readyCompleter.complete();
    if (_queue.length > 0) unawaited(_dispatcher.flush());
  }

  /// Stops timers and the lifecycle observer. Queued events stay stored and are sent after the next [init].
  Future<void> dispose() async {
    if (identical(_instance, this)) _instance = null;
    if (!_ready) return;
    _releaseLaunch();
    _timer?.cancel();
    _dispatcher.dispose();
    _queue.close();
    if (observeLifecycle) WidgetsBinding.instance.removeObserver(this);
    if (_ownsClient) _client.close();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden || state == AppLifecycleState.detached) {
      _releaseLaunch();
      _queue.save();
      unawaited(_dispatcher.flush());
    }
  }

  // --- privacy ---

  /// Whether the user consented (a persisted install id is used).
  bool get hasConsent => _installId != null;

  /// Whether the user opted out.
  bool get optedOut => _optOut;

  /// The visitor id sent now: the install id with consent, else the per-launch id.
  String get visitorId => _installId ?? _launchVid;

  /// `true` stores a random install id on the device and sends it with `consent: true`, so visits of later
  /// launches are linked. `false` deletes the id and rewrites the stored queue at once: queued events lose the install
  /// id, the user id and the consent flag and get the per-launch id.
  void setConsent(bool granted) => _whenReady(() {
    if (granted) {
      final id = _installId ??= _randomHex(Random.secure());
      _store((p) => p.setString(_installIdKey, id));
    } else {
      _installId = null;
      _store((p) => p.remove(_installIdKey));
      _queue.rewrite(_withoutConsent);
    }
  });

  /// `true` stops tracking and deletes queued events; persisted until called with `false`.
  void setOptOut(bool optOut) => _whenReady(() {
    _optOut = optOut;
    _store((p) => p.setBool(_optOutKey, optOut));
    if (optOut) {
      _queue
        ..clear()
        ..save();
    }
  });

  /// The signed-in user's id (at most 200 characters), `null` after sign-out. Sent only with consent, and then
  /// stored inside queued events until they are sent; adnek stores a keyed hash of it, never the id.
  void setUserId(String? userId) => _whenReady(() {
    final id = userId?.trim();
    _userId = id == null || id.isEmpty ? null : clip(id, maxUserId);
  });

  /// A custom dimension: every event queued after this call carries the prop [key] = [value] (at most 256
  /// characters) until it is set again, or removed with `null`. Name the key in adnek under Settings › Custom
  /// dimensions: scope *action* reports each event's value, scope *visit* the visit's first value. [key]:
  /// `[A-Za-z0-9_.-]{1,64}`. Held in memory only; an event's own props win over a dimension with the same key, and
  /// an event carries at most 30 props.
  void setDimension(String key, String? value) {
    if (!isPropKey(key)) return _warn('setDimension needs a key of 1-64 letters, digits, _ . or -');
    final v = value?.trim();
    _whenReady(() => v == null || v.isEmpty ? _dimensions.remove(key) : _dimensions[key] = clip(v, maxPropValue));
  }

  /// [url] for a web page in a web view, with the app's visitor id in the parameter `adnek_xd`, so the page's adnek
  /// tracker continues this visitor (the web tracker's cross-domain hand-off). Only with [setConsent]: otherwise,
  /// after [setOptOut], before [init] has completed or for a URL that is not http(s), [url] comes back without the
  /// parameter. The id is valid for 2 minutes, so call this right before loading the page; the page needs
  /// `data-cross-domain` and the visitor's consent there too.
  Uri webViewUrl(Uri url) {
    final s = url.toString();
    final out = crossDomainUrl(s, _ready && !_optOut ? _installId : null, _now());
    return out == s ? url : Uri.parse(out);
  }

  // --- tracking ---

  /// A screen view: a pageview of `app://<appId>/<path>` titled [name]. [path] defaults to [name] as a slug
  /// (`"Order History"` → `order-history`). The first screen after [trackDeepLink] carries its campaign parameters.
  void trackScreen(String name, {String? path}) {
    final slug = slugPath(path ?? name);
    if (name.trim().isEmpty && slug.isEmpty) return _warn('trackScreen needs a name');
    _track('pageview', () {
      _screenUrl = clipBytes('app://${_ctx!.appId}/$slug', maxUrl);
      final q = _campaign; // percent-encoded: length = bytes
      _campaign = null;
      final url = q == null || utf8.encode(_screenUrl).length + q.length + 1 > maxUrl ? _screenUrl : '$_screenUrl?$q';
      return {'url': url, 'title': clip(name.trim(), maxTitle)};
    });
  }

  /// A custom event: [name] 1–200 characters, an optional numeric [value] and up to 30 [props] (keys
  /// `[A-Za-z0-9_.-]{1,64}`, values stringified, at most 256 characters; invalid props are dropped).
  void trackEvent(String name, {num? value, Map<String, Object?>? props}) {
    final n = name.trim();
    if (n.isEmpty) return _warn('trackEvent needs a name');
    final p = cleanProps(props);
    _track('event', () => {'name': clip(n, maxName), 'value': finite(value), 'props': p});
  }

  /// A manual goal conversion (goal type "manual" in adnek) with optional [revenue] in the site currency.
  void trackGoal(int goalId, {num? revenue}) {
    if (goalId <= 0) return _warn('trackGoal needs a positive goal id');
    if (revenue != null && !isMoney(revenue)) return _warn('goal revenue must be 0 to 10^12');
    _track('event', () => {'name': 'goal:$goalId', 'value': revenue});
  }

  /// An in-app search; [count] = number of results (0 shows under "No results").
  void trackSearch(String keyword, {String? category, int? count}) {
    final k = keyword.trim();
    if (k.isEmpty) return _warn('trackSearch needs a keyword');
    final props = {
      'search': clip(k, maxPropValue),
      if (category != null && category.trim().isNotEmpty) 'search_cat': clip(category.trim(), maxPropValue),
      if (count != null && count >= 0) 'search_count': '$count',
    };
    _track('search', () => {'props': props});
  }

  /// A link that leaves the app ([url]: absolute http(s) URL).
  void trackOutlink(String url) => _link('outlink', url);

  /// A file download ([url]: absolute http(s) URL).
  void trackDownload(String url) => _link('download', url);

  void _link(String type, String url) {
    if (!isHttpUrl(url)) return _warn('$type needs an absolute http(s) URL of at most $maxUrl bytes');
    _track(type, () => {'name': url});
  }

  /// A content block was shown ([name] required; [piece] e.g. the banner image, [target] e.g. the link).
  void trackContentImpression(String name, {String? piece, String? target}) =>
      _content('content_impression', name, piece, target);

  /// A content block was tapped.
  void trackContentInteraction(String name, {String? piece, String? target}) =>
      _content('content_interaction', name, piece, target);

  void _content(String type, String name, String? piece, String? target) {
    final n = name.trim();
    if (n.isEmpty) return _warn('$type needs a name');
    final props = cleanProps({'content_name': n, 'content_piece': piece, 'content_target': target});
    _track(type, () => {'props': props});
  }

  /// A product detail view.
  void trackProductView(AdnekItem item) {
    final it = _item(item, view: true);
    if (it == null) return;
    _track(
      'product_view',
      () => {
        'items': [it],
      },
    );
  }

  /// The whole cart after a change (not the change), with its [total].
  void trackCartUpdate(List<AdnekItem> items, {required num total}) {
    final its = _items(items);
    if (its == null) return;
    if (!isMoney(total)) return _warn('cart total must be 0 to 10^12');
    _track('cart_update', () => {'items': its, 'revenue': total});
  }

  /// An order, once per [orderId]. [revenue] is the grand total; [currency] (ISO 4217) defaults to the site
  /// currency and must match it.
  void trackOrder({
    required String orderId,
    required num revenue,
    List<AdnekItem> items = const [],
    num? subtotal,
    num? tax,
    num? shipping,
    num? discount,
    String? currency,
  }) {
    final id = orderId.trim();
    if (id.isEmpty || id.runes.length > maxOrderId) return _warn('orderId must be 1-$maxOrderId characters');
    final money = {'revenue': revenue, 'subtotal': subtotal, 'tax': tax, 'shipping': shipping, 'discount': discount};
    for (final MapEntry(:key, :value) in money.entries) {
      if (value != null && !isMoney(value)) return _warn('order $key must be 0 to 10^12');
    }
    if (currency != null && !isCurrency(currency)) return _warn('currency must be an ISO 4217 code such as EUR');
    final its = _items(items);
    if (its == null) return;
    _track('order', () => {'order_id': id, ...money, 'currency': currency, 'items': its});
  }

  List<Map<String, Object?>>? _items(List<AdnekItem> items) {
    if (items.length > maxItems) return _warn('at most $maxItems items');
    final out = <Map<String, Object?>>[];
    for (final i in items) {
      final it = _item(i, view: false);
      if (it == null) return null;
      out.add(it);
    }
    return out;
  }

  Map<String, Object?>? _item(AdnekItem i, {required bool view}) {
    final sku = i.sku.trim();
    if (sku.isEmpty || sku.runes.length > maxSku) return _warn('item sku must be 1-$maxSku characters');
    final price = i.price, q = i.quantity;
    if (price != null && !isMoney(price)) return _warn('item price must be 0 to 10^12');
    if (!view && q != null && (q < 1 || q > maxQuantity)) return _warn('item quantity must be 1-$maxQuantity');
    final name = i.name?.trim(), category = i.category?.trim();
    return {
      'sku': sku,
      if (name != null && name.isNotEmpty) 'name': clip(name, maxName),
      if (category != null && category.isNotEmpty) 'category': clip(category, maxName),
      'price': ?price,
      if (!view) 'quantity': ?q,
    };
  }

  /// Remembers the campaign parameters (`utm_*`, `mtm_*`, `pk_*`) of a deep link that opened the app; the next
  /// [trackScreen] carries them, so the visit is attributed to the campaign.
  void trackDeepLink(Uri uri) {
    final Map<String, String> query;
    try {
      query = uri.queryParameters;
    } on FormatException catch (e) {
      return _log('ignored a deep link with a malformed query: $e');
    }
    final params = {
      for (final e in query.entries)
        if (_campaignParam.hasMatch(e.key)) e.key: e.value,
    };
    if (params.isEmpty) return;
    final q = Uri(queryParameters: params).query;
    _whenReady(() => _campaign = q);
  }

  static final _campaignParam = RegExp(r'^(utm|mtm|pk)_', caseSensitive: false);

  /// A handled or unhandled error: its type, its message (at most 256 characters) and [stackTrace] (at most 16 KiB).
  /// E-mail addresses and long digit runs are removed before sending. A [fatal] error is sent right away. At most
  /// [maxExceptionsPerMinute] per error type are kept, and an error raised while reporting one is not reported.
  void trackException(Object error, StackTrace? stackTrace, {bool fatal = false}) {
    if (_reporting) return;
    _reporting = true;
    try {
      final type = clip(error.runtimeType.toString(), maxName);
      final minute = _now().millisecondsSinceEpoch ~/ 60000;
      if (minute != _exceptionMinute) {
        _exceptionMinute = minute;
        _exceptionCounts.clear();
      }
      final n = _exceptionCounts[type] = (_exceptionCounts[type] ?? 0) + 1;
      if (n > maxExceptionsPerMinute) return _log('dropped a $type: more than $maxExceptionsPerMinute this minute');
      final message = clip(scrub(error.toString()), maxPropValue);
      final stack = stackTrace == null ? '' : clipBytes(scrub(stackTrace.toString()), maxStackBytes);
      _track(
        'exception',
        () => {
          'name': type,
          'props': {'message': message, 'fatal': fatal ? '1' : '0'},
          if (stack.isNotEmpty) 'stack': stack,
        },
      );
      if (fatal) unawaited(flush());
    } catch (e) {
      _warn('could not track an exception: $e');
    } finally {
      _reporting = false;
    }
  }

  /// See [trackException].
  static const maxExceptionsPerMinute = 5;
  bool _reporting = false;
  int _exceptionMinute = 0;
  final _exceptionCounts = <String, int>{};

  static bool _capturing = false;

  /// Reports uncaught errors: chains `FlutterError.onError` (errors the framework caught, non-fatal) and
  /// `PlatformDispatcher.instance.onError` (uncaught errors, fatal). Existing handlers keep running and decide as
  /// before. Call once after [init]; further calls do nothing.
  static void captureErrors() {
    if (_capturing) return;
    _capturing = true;
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      _instance?.trackException(details.exception, details.stack, fatal: false);
      previous?.call(details);
    };
    final dispatcher = PlatformDispatcher.instance;
    final previousOnError = dispatcher.onError;
    dispatcher.onError = (error, stack) {
      _instance?.trackException(error, stack, fatal: true);
      return previousOnError?.call(error, stack) ?? false;
    };
  }

  /// Sends queued events now, ignoring a running backoff (not a server's request to wait). Never throws.
  Future<void> flush() async {
    await _readyCompleter.future;
    _releaseLaunch();
    await _dispatcher.flush(force: true);
  }

  // --- internals ---

  void _whenReady(void Function() f) {
    if (_ready) return f();
    if (_pending.length < 1000) _pending.add(f);
  }

  /// Queues an event; [fields] runs once the SDK is ready (null values are left out).
  void _track(String type, Map<String, Object?> Function() fields) {
    final ts = _now().millisecondsSinceEpoch;
    _whenReady(() {
      if (_optOut) return;
      final e = _event(type, fields(), ts);
      _releaseLaunch(url: e['url']);
      _enqueue(e);
    });
  }

  /// app_install / app_update of this launch. It waits for the first event and takes its URL (with a deep link's
  /// campaign), so the install shares the visit, entry screen and campaign of the first screen instead of opening a
  /// visit of its own at `app://<app id>/`. Without an event it goes out with the next flush.
  ({String type, Map<String, Object?> fields, int ts})? _launch;

  void _releaseLaunch({Object? url}) {
    final l = _launch;
    _launch = null;
    if (l == null || _optOut) return;
    _enqueue(_event(l.type, {...l.fields, 'url': ?url}, l.ts));
  }

  Map<String, Object?> _event(String type, Map<String, Object?> fields, int ts) {
    final f = fields..removeWhere((_, v) => v == null);
    if (_dimensions.isNotEmpty) {
      final props = <String, Object?>{...?f['props'] as Map<String, Object?>?}; // an event's own props win
      for (final d in _dimensions.entries) {
        if (props.length < maxProps) props.putIfAbsent(d.key, () => d.value);
      }
      f['props'] = props;
    }
    final ctx = _ctx!;
    final consent = _installId != null;
    return {
      'site': config.siteId,
      'type': type,
      'url': _screenUrl,
      ...f,
      'ts': ts,
      'eid': uuid4(), // kept with the queued event: every retry sends the same id, the server stores it once
      'vid': visitorId,
      if (consent) 'consent': true,
      if (consent) 'uid': ?_userId,
      'app': ctx.app,
      if (ctx.screen.isNotEmpty) 'screen': ctx.screen,
      if (ctx.lang.isNotEmpty) 'lang': ctx.lang,
    };
  }

  void _enqueue(Map<String, Object?> e) {
    final json = jsonEncode(e);
    if (config.dryRun) return _log('dry run: $json');
    _log('queued: $json');
    _queue.add(json);
    if (_queue.length >= flushAt) unawaited(_dispatcher.flush());
  }

  /// [event] without install id, user id and consent flag (consent revoked after it was queued).
  String _withoutConsent(String event) {
    if (!event.contains('"consent":true')) return event;
    final m = jsonDecode(event) as Map<String, Object?>
      ..remove('consent')
      ..remove('uid')
      ..['vid'] = _launchVid;
    return jsonEncode(m);
  }

  void _store(Future<bool> Function(SharedPreferences prefs) write) {
    if (config.dryRun) return; // a dry run writes nothing
    if (_prefs case final p?) persist(() => write(p), _log);
  }

  void _log(String m) {
    if (config.debug || config.dryRun) developer.log(m, name: 'adnek');
  }

  /// Logs a misuse (always, it is a bug in the calling code) and returns null, so validators can `return _warn(..)`.
  Null _warn(String m) {
    developer.log(m, name: 'adnek', level: 900);
    return null;
  }

  static String _randomHex(Random r) =>
      List.generate(8, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

  static final _secure = Random.secure();

  /// A random UUID v4 in canonical form (cryptographically random).
  @visibleForTesting
  static String uuid4() {
    final b = List.generate(16, (_) => _secure.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40; // version 4
    b[8] = (b[8] & 0x3f) | 0x80; // variant 10
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  static Uri _eventUrl(String endpoint) {
    final u = Uri.tryParse(endpoint.trim());
    final local = const {'localhost', '127.0.0.1', '10.0.2.2'}.contains(u?.host);
    if (u == null || u.host.isEmpty || !(u.scheme == 'https' || (u.scheme == 'http' && kDebugMode && local))) {
      throw ArgumentError.value(
        endpoint,
        'endpoint',
        'must be an https:// origin (http:// only for localhost/10.0.2.2 in debug builds)',
      );
    }
    final path = u.path.endsWith('/') ? u.path.substring(0, u.path.length - 1) : u.path;
    return Uri(scheme: u.scheme, host: u.host, port: u.hasPort ? u.port : null, path: '$path/api/event');
  }
}
