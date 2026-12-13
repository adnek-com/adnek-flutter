import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:adnek_flutter/src/dispatcher.dart';
import 'package:adnek_flutter/src/queue.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Random whose nextDouble is fixed, so the jitter is predictable.
class FixedRandom implements Random {
  FixedRandom(this.value);
  final double value;
  @override
  double nextDouble() => value;
  @override
  int nextInt(int max) => 0;
  @override
  bool nextBool() => false;
}

void main() {
  var now = DateTime.utc(2026, 12, 13, 12);
  late EventQueue queue;
  late List<List<int>> requests; // event ids per request
  late List<Set<Object?>> sents; // distinct `sent` values per request
  late Future<http.Response> Function(List<int> ids) respond;
  late Dispatcher d;

  String ev(int i) => jsonEncode({'i': i, 'ts': now.millisecondsSinceEpoch});

  Dispatcher make({double jitter = 1}) => Dispatcher(
    queue: queue,
    client: MockClient((req) {
      final events = (jsonDecode(req.body) as List<dynamic>).cast<Map<String, dynamic>>();
      requests.add([for (final e in events) e['i'] as int]);
      sents.add({for (final e in events) e['sent']});
      now = now.add(const Duration(milliseconds: 1)); // the next attempt happens later
      return respond(requests.last);
    }),
    url: Uri.parse('https://a.example/api/event'),
    headers: const {},
    log: (_) {},
    now: () => now,
    random: FixedRandom(jitter),
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    queue = EventQueue(await SharedPreferences.getInstance());
    requests = [];
    sents = [];
    now = DateTime.utc(2026, 12, 13, 12);
    d = make();
  });
  tearDown(() {
    d.dispose();
    queue.close();
  });

  void fill(int n) {
    for (var i = 0; i < n; i++) {
      queue.add(ev(i));
    }
  }

  test('every attempt carries a fresh `sent` (device clock), one value per request, never queued', () async {
    fill(4);
    final start = now.millisecondsSinceEpoch;
    respond = (ids) async => http.Response('', ids.length > 1 ? 413 : 202); // split: several attempts
    await d.flush();
    expect(requests.length, 7);
    expect(sents.every((s) => s.length == 1), isTrue, reason: 'identical across one request');
    final values = [for (final s in sents) s.single as int];
    expect(values.toSet().length, values.length, reason: 'fresh per attempt');
    expect(values.first, start);

    queue.add(ev(9));
    respond = (_) async => http.Response('', 503);
    await d.flush();
    queue.save();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(EventQueue.key)!.single, isNot(contains('"sent"')));
    expect(queue.items.single, isNot(contains('"sent"')));
  });

  test('202 empties the queue in batches of 50', () async {
    fill(120);
    respond = (_) async => http.Response('', 202);
    await d.flush();
    expect(requests.map((r) => r.length), [50, 50, 20]);
    expect(queue.length, 0);
  });

  test('5xx and network errors keep the queue and back off exponentially up to 5 min', () async {
    fill(3);
    respond = (_) async => http.Response('', 503);
    final delays = <int>[];
    for (var i = 0; i < 10; i++) {
      await d.flush(force: true);
      delays.add(d.blockedUntil!.difference(now).inSeconds);
    }
    expect(delays, [2, 4, 8, 16, 32, 64, 128, 256, 300, 300]);
    expect(queue.length, 3);

    respond = (_) => Future.error(const SocketExceptionLike());
    await d.flush(force: true);
    expect(queue.length, 3);
  });

  test('jitter keeps the delay between half and the full backoff', () async {
    d.dispose();
    d = make(jitter: 0);
    fill(1);
    respond = (_) async => http.Response('', 500);
    await d.flush();
    expect(d.blockedUntil!.difference(now), const Duration(seconds: 1));
  });

  test('automatic sends wait for the backoff, forced ones do not; success resets it', () async {
    fill(1);
    respond = (_) async => http.Response('', 500);
    await d.flush();
    expect(requests.length, 1);
    await d.flush();
    expect(requests.length, 1, reason: 'still blocked');
    now = now.add(const Duration(seconds: 3));
    respond = (_) async => http.Response('', 202);
    await d.flush();
    expect(requests.length, 2);
    expect(d.blockedUntil, isNull);
  });

  test('429 honours Retry-After', () async {
    fill(1);
    respond = (_) async => http.Response('', 429, headers: {'retry-after': '42'});
    await d.flush();
    expect(d.blockedUntil!.difference(now), const Duration(seconds: 42));
    expect(queue.length, 1);
    await d.flush(force: true);
    expect(requests.length, 1, reason: 'a forced flush still honours Retry-After');
  });

  test('Retry-After: 0 waits at least a second', () async {
    fill(1);
    respond = (_) async => http.Response('', 429, headers: {'retry-after': '0'});
    await d.flush();
    expect(d.blockedUntil!.difference(now), const Duration(seconds: 1));
    await d.flush(force: true);
    expect(requests.length, 1);
  });

  test('dispose stops a send in flight: its answer touches neither queue nor backoff', () async {
    fill(60);
    final gate = Completer<http.Response>();
    respond = (_) => gate.future;
    final f = d.flush();
    await pumpEventQueue();
    d.dispose();
    gate.complete(http.Response('', 503));
    await f;
    expect(d.blockedUntil, isNull);
    expect(requests.length, 1);
    expect(queue.length, 60);
    await d.flush(force: true);
    expect(requests.length, 1);
  });

  test('events removed meanwhile (opt-out) are not sent by a running 400 or 413 retry', () async {
    fill(4);
    respond = (ids) async {
      queue.clear(); // opt-out while the request is in flight
      return http.Response('', ids.length > 1 ? 400 : 202);
    };
    await d.flush();
    expect(requests, [
      [0, 1, 2, 3],
    ]);
    fill(4);
    respond = (ids) async {
      queue.clear();
      return http.Response('', 413);
    };
    await d.flush();
    expect(requests.length, 2);
  });

  test('400 retries each event alone once and drops only the failing ones', () async {
    fill(3);
    respond = (ids) async => http.Response('', ids.length > 1 || ids.single == 1 ? 400 : 202);
    await d.flush();
    expect(requests, [
      [0, 1, 2],
      [0],
      [1],
      [2],
    ]);
    expect(queue.length, 0);
  });

  test('400 with an invalid list drops exactly those events and resends the rest at once', () async {
    fill(4);
    final problem = jsonEncode({
      'title': 'Invalid payload',
      'invalid': [
        {'index': 1, 'detail': 'event 1: bad'},
        {'index': 3, 'detail': 'event 3: bad'},
      ],
    });
    respond = (ids) async => ids.length == 4 ? http.Response(problem, 400) : http.Response('', 202);
    await d.flush();
    expect(requests, [
      [0, 1, 2, 3],
      [0, 2],
    ]);
    expect(queue.length, 0);
  });

  test('400 whose invalid list names no event of the batch falls back to one by one', () async {
    fill(2);
    final problem = jsonEncode({
      'invalid': [
        {'index': 7, 'detail': 'out of range'},
      ],
    });
    respond = (ids) async => ids.length > 1 ? http.Response(problem, 400) : http.Response('', 202);
    await d.flush();
    expect(requests, [
      [0, 1],
      [0],
      [1],
    ]);
    expect(queue.length, 0);
  });

  test('400 for a single event drops it without a retry', () async {
    fill(1);
    respond = (_) async => http.Response('', 400);
    await d.flush();
    expect(requests.length, 1);
    expect(queue.length, 0);
  });

  test('413 splits the batch; a single event that is too large is dropped', () async {
    fill(4);
    respond = (ids) async => http.Response('', ids.length > 1 || ids.single == 3 ? 413 : 202);
    await d.flush();
    expect(requests, [
      [0, 1, 2, 3],
      [0, 1],
      [0],
      [1],
      [2, 3],
      [2],
      [3],
    ]);
    expect(queue.length, 0);
  });

  test('only one request is in flight; concurrent flushes share it', () async {
    fill(2);
    final gate = Completer<http.Response>();
    respond = (_) => gate.future;
    final a = d.flush(), b = d.flush(force: true);
    await pumpEventQueue();
    expect(requests.length, 1);
    gate.complete(http.Response('', 202));
    await Future.wait([a, b]);
    expect(requests.length, 1);
    expect(queue.length, 0);
  });
}

class SocketExceptionLike implements Exception {
  const SocketExceptionLike();
}
