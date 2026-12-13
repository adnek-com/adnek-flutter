import 'package:flutter/widgets.dart';

import 'adnek.dart';

/// Tracks a screen view whenever a route becomes visible: pushed, replaced, or uncovered by a pop. Works with
/// `Navigator` (1.0 and pages), `MaterialApp.navigatorObservers` and go_router's `GoRouter(observers: ...)`.
///
/// The screen name comes from [nameExtractor] (default: `RouteSettings.name`); routes without a name are not
/// tracked. Dialogs, bottom sheets and menus (`PopupRoute`) are ignored unless [trackPopups] is set.
class AdnekNavigatorObserver extends NavigatorObserver {
  AdnekNavigatorObserver({this.nameExtractor = defaultNameExtractor, this.trackPopups = false, Adnek? adnek})
    : _adnek = adnek;

  final String? Function(RouteSettings settings) nameExtractor;
  final bool trackPopups;
  final Adnek? _adnek;

  static String? defaultNameExtractor(RouteSettings settings) => settings.name;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _track(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _track(newRoute);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_tracked(route)) _track(previousRoute); // closing an ignored dialog is no new screen view
  }

  bool _tracked(Route<dynamic>? route) => route is PageRoute || (trackPopups && route is PopupRoute);

  void _track(Route<dynamic>? route) {
    if (route == null || !_tracked(route)) return;
    final name = nameExtractor(route.settings);
    if (name == null || name.trim().isEmpty) return;
    (_adnek ?? Adnek.instance).trackScreen(name);
  }
}
