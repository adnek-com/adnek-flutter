// Decoded JSON in assertions.
// ignore_for_file: avoid_dynamic_calls

import 'dart:convert';

import 'package:adnek_flutter/src/queue.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

String ev(int i, DateTime ts, {String pad = ''}) =>
    jsonEncode({'i': i, 'ts': ts.millisecondsSinceEpoch, if (pad.isNotEmpty) 'pad': pad});

void main() {
  final now = DateTime.utc(2026, 12, 13, 12);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('drops the oldest events beyond maxEvents', () async {
    final q = EventQueue(null, maxEvents: 3);
    for (var i = 0; i < 5; i++) {
      q.add(ev(i, now));
    }
    expect(q.items.map((s) => jsonDecode(s)['i']), [2, 3, 4]);
  });

  test('drops the oldest events beyond maxBytes, keeps the newest one', () async {
    final q = EventQueue(null, maxBytes: 300);
    for (var i = 0; i < 4; i++) {
      q.add(ev(i, now, pad: 'x' * 100));
    }
    expect(q.length, 2);
    expect(jsonDecode(q.items.last)['i'], 3);
  });

  test('persists across instances; a closed queue writes no more', () async {
    final prefs = await SharedPreferences.getInstance();
    EventQueue(prefs)
      ..add(ev(1, now))
      ..add(ev(2, now))
      ..close();
    final q2 = EventQueue(prefs);
    expect(q2.length, 2);
    q2
      ..remove([q2.items.first])
      ..save();
    expect(EventQueue(prefs).items.map((s) => jsonDecode(s)['i']), [2]);
    q2
      ..close()
      ..clear()
      ..save();
    expect(EventQueue(prefs).length, 1);
  });

  testWidgets('writes are coalesced: one write per writeDelay', (tester) async {
    final prefs = await SharedPreferences.getInstance();
    final q = EventQueue(prefs)
      ..add(ev(1, now))
      ..add(ev(2, now));
    expect(prefs.getStringList(EventQueue.key), isNull);
    await tester.pump(EventQueue.writeDelay);
    expect(prefs.getStringList(EventQueue.key)!.length, 2);
    q.add(ev(3, now));
    await tester.pump(EventQueue.writeDelay);
    expect(prefs.getStringList(EventQueue.key)!.length, 3);
  });

  test('rewrite replaces every event and writes at once', () async {
    final prefs = await SharedPreferences.getInstance();
    EventQueue(prefs)
      ..add(ev(1, now))
      ..rewrite((s) => s.replaceFirst('"i":1', '"i":9'));
    expect(jsonDecode(prefs.getStringList(EventQueue.key)!.single)['i'], 9);
  });

  test('a failing write is logged, never thrown', () async {
    final logs = <String>[];
    persist(() => Future.error(StateError('quota exceeded')), logs.add);
    persist(() => throw StateError('sync'), logs.add);
    await pumpEventQueue();
    expect(logs, ['could not store: Bad state: quota exceeded', 'could not store: Bad state: sync']);
  });

  test('batch drops events older than 24 h and unreadable ones', () async {
    final q = EventQueue(null)
      ..add(ev(1, now.subtract(const Duration(hours: 25))))
      ..add('not json')
      ..add(ev(2, now.subtract(const Duration(hours: 23))));
    expect(q.batch(now).map((s) => jsonDecode(s)['i']), [2]);
    expect(q.length, 1);
  });

  test('expiry uses the device clock that wrote ts, so a wrong clock keeps events', () async {
    final clock1970 = DateTime.utc(1970, 1, 2);
    final q = EventQueue(null)..add(ev(1, clock1970));
    expect(q.batch(clock1970.add(const Duration(hours: 23))).length, 1);
  });

  test('batch holds at most 50 events and stays under the body limit', () async {
    final q = EventQueue(null);
    for (var i = 0; i < 60; i++) {
      q.add(ev(i, now));
    }
    expect(q.batch(now).length, 50);

    q.clear();
    for (var i = 0; i < 10; i++) {
      q.add(ev(i, now, pad: 'x' * 16000));
    }
    final b = q.batch(now);
    expect(b.length, 3);
    expect(utf8.encode('[${b.join(',')}]').length, lessThan(64 * 1024));
  });
}
