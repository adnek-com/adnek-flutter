import 'package:flutter/foundation.dart';

/// Settings for [Adnek.init].
@immutable
class AdnekConfig {
  const AdnekConfig({
    required this.endpoint,
    required this.siteId,
    this.appId,
    this.debug = false,
    this.dryRun = false,
  });

  /// Origin of your adnek instance, e.g. `https://analytics.example.com`. Events go to `<endpoint>/api/event`.
  /// Must be HTTPS; plain HTTP is allowed in debug builds for `localhost`, `127.0.0.1` and `10.0.2.2` (Android
  /// emulator) only.
  final String endpoint;

  /// The app's site id in adnek.
  final int siteId;

  /// App id used as host of the screen URLs (`app://<appId>/<path>`). It must be one of the site's hosts in adnek.
  /// Defaults to the iOS bundle id / Android package name / macOS bundle id, on the web to the page's host. Set it on
  /// Windows and Linux, where the default is the Dart package name.
  final String? appId;

  /// Logs every event and every response via `dart:developer` (`log`, name `adnek`).
  final bool debug;

  /// Logs events instead of queueing and sending them. Nothing is sent, also not events queued by earlier launches
  /// (they stay stored).
  final bool dryRun;
}

/// A product in an ecommerce event: the viewed product, a cart line or an order line.
@immutable
class AdnekItem {
  const AdnekItem({required this.sku, this.name, this.category, this.price, this.quantity});

  /// Product id, 1–100 characters (required).
  final String sku;

  /// Product name and category, at most 200 characters each.
  final String? name;
  final String? category;

  /// Unit price in the site currency, 0 to 10^12.
  final num? price;

  /// Quantity, 1 to 1,000,000 (default 1). Ignored for product views.
  final int? quantity;
}
