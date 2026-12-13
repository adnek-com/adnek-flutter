// Example app for adnek_flutter. Add platform folders with `flutter create .` in this directory, then `flutter run`.
import 'package:adnek_flutter/adnek_flutter.dart';
// material.dart works on every supported Flutter (>= 3.38.1); it is deprecated from 3.47 in favour of
// package:material_ui. Switch the example once the minimum Flutter is 3.47.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

Future<void> main() async {
  await Adnek.init(
    const AdnekConfig(
      endpoint: 'https://analytics.example.com', // your adnek instance
      siteId: 1, // the app's site id in adnek
      debug: true, // logs events and responses (DevTools / console, name "adnek")
    ),
  );
  Adnek.captureErrors();
  runApp(const ExampleApp());
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'adnek example',
    navigatorObservers: [AdnekNavigatorObserver()], // a screen view per named route
    routes: {'/': (_) => const HomeScreen(), '/product': (_) => const ProductScreen()},
  );
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final adnek = Adnek.instance;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('adnek example')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SwitchListTile(
          title: const Text('Analytics consent'),
          subtitle: const Text('Off: a new random id per app launch, nothing stored'),
          value: adnek.hasConsent,
          onChanged: (v) => setState(() => adnek.setConsent(v)),
        ),
        SwitchListTile(
          title: const Text('Opt out'),
          value: adnek.optedOut,
          onChanged: (v) => setState(() => adnek.setOptOut(v)),
        ),
        FilledButton(
          onPressed: () => adnek.trackEvent('signup_click', props: {'plan': 'pro'}),
          child: const Text('Track an event'),
        ),
        const SizedBox(height: 8),
        FilledButton(onPressed: () => Navigator.pushNamed(context, '/product'), child: const Text('Open a product')),
        const SizedBox(height: 8),
        OutlinedButton(
          onPressed: () => adnek.trackException(StateError('example error'), StackTrace.current),
          child: const Text('Report a handled error'),
        ),
        const SizedBox(height: 8),
        OutlinedButton(onPressed: adnek.flush, child: const Text('Send now (flush)')),
      ],
    ),
  );
}

const mug = AdnekItem(sku: 'MUG-01', name: 'Stoneware mug', category: 'Kitchen', price: 14.9);

class ProductScreen extends StatefulWidget {
  const ProductScreen({super.key});

  @override
  State<ProductScreen> createState() => _ProductScreenState();
}

class _ProductScreenState extends State<ProductScreen> {
  @override
  void initState() {
    super.initState();
    Adnek.instance.trackProductView(mug); // once per visit of the screen, not per build
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Stoneware mug')),
      body: Center(
        child: FilledButton(
          onPressed: () {
            Adnek.instance
              ..trackCartUpdate([mug], total: 14.9)
              ..trackOrder(orderId: 'A-${DateTime.now().millisecondsSinceEpoch}', revenue: 14.9, items: [mug]);
            Navigator.pop(context);
          },
          child: const Text('Buy'),
        ),
      ),
    );
  }
}
