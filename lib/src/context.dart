import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'limits.dart';

/// Version of this SDK (kept equal to pubspec.yaml by a test).
const sdkVersion = '0.1.1';

/// What the SDK reports about the app and the device: no identifiers, nothing that fingerprints a device beyond what
/// a browser user agent carries.
@immutable
class AppContext {
  const AppContext({
    required this.appId,
    this.version = '',
    this.build = '',
    this.platform = '',
    this.os = '',
    this.osVersion = '',
    this.device = '',
    this.deviceType = '',
    this.screen = '',
    this.lang = '',
  });

  final String appId, version, build, platform, os, osVersion, device, deviceType;

  /// Logical screen size (`390x844`) and locale (`de-DE`).
  final String screen, lang;

  /// The `app` object of every event (empty values left out).
  Map<String, String> get app => {
    for (final (k, v, max) in [
      ('version', version, 32),
      ('build', build, 32),
      ('platform', platform, 32),
      ('os', os, 32),
      ('os_version', osVersion, 32),
      ('device', device, 64),
      ('device_type', deviceType, 32),
      ('sdk', 'flutter/$sdkVersion', 32),
    ])
      if (v.isNotEmpty) k: clip(v, max),
  };

  /// `adnek-flutter/0.1.1 (Android 15; Pixel 8) com.example.app/1.2.0`, printable ASCII only. Always has ` (`: the
  /// collector's bot check reads only the part before it.
  String get userAgent {
    String a(String s) => s.replaceAll(RegExp(r'[^\x20-\x7E]'), '').replaceAll(RegExp('[()]'), '').trim();
    final osPart = a('$os $osVersion');
    final dev = a(device);
    final inner = [if (osPart.isNotEmpty) osPart, if (dev.isNotEmpty) dev].join('; ');
    return 'adnek-flutter/$sdkVersion (${inner.isEmpty ? 'unknown' : inner}) ${a(appId)}/${a(version)}';
  }

  /// The app id without `AdnekConfig.appId`: on the web the page's host, elsewhere the package name (iOS bundle id,
  /// Android package name; on Windows and Linux the Dart package name).
  @visibleForTesting
  static String defaultAppId(String packageName, {bool web = kIsWeb, String? host}) {
    final id = web ? host ?? Uri.base.host : packageName;
    return id.isEmpty ? 'app' : id;
  }

  /// Reads the context from package_info_plus, device_info_plus and the platform dispatcher. Never throws: what cannot
  /// be read stays empty.
  static Future<AppContext> load({String? appId}) async {
    var packageName = '', version = '', build = '';
    try {
      final p = await PackageInfo.fromPlatform();
      (packageName, version, build) = (p.packageName, p.version, p.buildNumber);
    } catch (_) {}
    final id = appId == null || appId.isEmpty ? defaultAppId(packageName) : appId;

    final dispatcher = PlatformDispatcher.instance;
    var screen = '';
    double? shortest;
    if (dispatcher.displays.isNotEmpty) {
      final d = dispatcher.displays.first;
      final w = (d.size.width / d.devicePixelRatio).round(), h = (d.size.height / d.devicePixelRatio).round();
      if (w > 0 && h > 0 && w < 100000 && h < 100000) {
        screen = '${w}x$h';
        shortest = (w < h ? w : h).toDouble();
      }
    }
    final lang = clip(dispatcher.locale.toLanguageTag(), 35);
    final mobileType = shortest == null ? '' : (shortest >= 600 ? 'tablet' : 'mobile');

    var platform = '', os = '', osVersion = '', device = '', deviceType = '';
    try {
      final info = DeviceInfoPlugin();
      if (kIsWeb) {
        platform = 'web'; // OS and device come from the browser's user agent
      } else {
        switch (defaultTargetPlatform) {
          case TargetPlatform.android:
            final a = await info.androidInfo;
            (platform, os, osVersion, device) = ('android', 'Android', a.version.release, a.model);
            deviceType = a.systemFeatures.contains('android.software.leanback') ? 'tv' : mobileType;
          case TargetPlatform.iOS:
            final i = await info.iosInfo;
            (platform, os, osVersion, device) = ('ios', i.systemName, i.systemVersion, i.modelName);
            deviceType = mobileType;
          case TargetPlatform.macOS:
            final m = await info.macOsInfo;
            (platform, os, device, deviceType) = ('macos', 'macOS', m.modelName, 'desktop');
            osVersion = '${m.majorVersion}.${m.minorVersion}.${m.patchVersion}';
          case TargetPlatform.windows:
            final w = await info.windowsInfo;
            (platform, os, deviceType) = ('windows', 'Windows', 'desktop');
            osVersion = w.buildNumber >= 22000 ? '11' : '${w.majorVersion}';
          case TargetPlatform.linux:
            final l = await info.linuxInfo;
            (platform, os, osVersion, deviceType) = ('linux', 'Linux', l.versionId ?? '', 'desktop');
          case TargetPlatform.fuchsia:
            break;
        }
      }
    } catch (_) {}

    return AppContext(
      appId: id,
      version: version,
      build: build,
      platform: platform,
      os: os,
      osVersion: osVersion,
      device: device,
      deviceType: deviceType,
      screen: screen,
      lang: lang,
    );
  }
}
