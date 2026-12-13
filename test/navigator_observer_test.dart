import 'dart:convert';

import 'package:adnek_flutter/adnek_flutter.dart';
import 'package:adnek_flutter/src/context.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Adnek adnek;
  late List<Map<String, dynamic>> sent;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'adnek.version': '1'});
    sent = [];
    adnek = Adnek.withDependencies(
      const AdnekConfig(endpoint: 'https://a.example', siteId: 1),
      client: MockClient((req) async {
        sent.addAll((jsonDecode(req.body) as List<dynamic>).cast<Map<String, dynamic>>());
        return http.Response('', 202);
      }),
      prefs: await SharedPreferences.getInstance(),
      context: const AppContext(appId: 'com.example.app', version: '1'),
      observeLifecycle: false,
    );
    await adnek.start();
  });
  tearDown(() => adnek.dispose());

  /// Sends and disposes (no queue write timer may outlive a widget test).
  Future<List<String?>> titles(WidgetTester tester) async {
    await tester.runAsync(adnek.flush);
    await adnek.dispose();
    return [for (final e in sent) e['title'] as String?];
  }

  // Widgets only (no Material), so the test runs unchanged before and after Material moved to package:material_ui.
  Widget button(String label, VoidCallback onTap) => GestureDetector(onTap: onTap, child: Text(label));

  Widget app(NavigatorObserver observer) => WidgetsApp(
    color: const Color(0xFF000000),
    navigatorObservers: [observer],
    initialRoute: '/',
    pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) =>
        PageRouteBuilder<T>(settings: settings, pageBuilder: (c, _, _) => builder(c)),
    routes: {
      '/': (c) => button('home', () => Navigator.pushNamed(c, '/detail')),
      '/detail': (c) => button(
        'detail',
        () => showGeneralDialog<void>(
          context: c,
          routeSettings: const RouteSettings(name: 'Confirm'),
          pageBuilder: (c, _, _) => button('close', () => Navigator.pop(c)),
        ),
      ),
    },
  );

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  testWidgets('tracks pushes and pops of pages, ignores dialogs', (tester) async {
    await tester.pumpWidget(app(AdnekNavigatorObserver(adnek: adnek)));
    await tap(tester, 'home');
    await tap(tester, 'detail');
    await tap(tester, 'close');
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(await titles(tester), ['/', '/detail', '/']);
    expect(sent[1]['url'], 'app://com.example.app/detail');
  });

  testWidgets('trackPopups and a custom name extractor', (tester) async {
    await tester.pumpWidget(
      app(
        AdnekNavigatorObserver(adnek: adnek, trackPopups: true, nameExtractor: (s) => s.name == '/' ? 'Home' : s.name),
      ),
    );
    await tap(tester, 'home');
    await tap(tester, 'detail');
    await tap(tester, 'close');
    expect(await titles(tester), ['Home', '/detail', 'Confirm', '/detail']);
  });
}
