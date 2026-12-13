import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'limits.dart';

/// Persistent, bounded event queue: encoded events in shared_preferences, oldest first. Over [maxEvents] or
/// [maxBytes] the oldest events are dropped; events older than [maxAge] are dropped before sending (the collector
/// rejects them anyway).
class EventQueue {
  EventQueue(this._prefs, {this.maxEvents = 1000, this.maxBytes = 2 * 1024 * 1024})
    : _items = List.of(_prefs.getStringList(key) ?? const <String>[]);

  static const key = 'adnek.queue';
  static const maxAge = Duration(hours: 24);

  final SharedPreferences _prefs;
  final int maxEvents;

  /// Bound on the stored size (shared_preferences is loaded into memory at app start).
  final int maxBytes;
  final List<String> _items;

  int get length => _items.length;
  List<String> get items => List.unmodifiable(_items);

  void add(String event) {
    _items.add(event);
    var bytes = _items.fold<int>(0, (n, s) => n + s.length);
    while (_items.length > maxEvents || (bytes > maxBytes && _items.length > 1)) {
      bytes -= _items.removeAt(0).length;
    }
    _save();
  }

  /// The oldest events that fit one request: at most 50 events and [maxBatchBytes] bytes. Drops stale events first;
  /// [now] must be the device clock that wrote `ts`, so a wrong device clock does not expire events (the collector
  /// corrects the clock with `sent`).
  List<String> batch(DateTime now) {
    final cutoff = now.subtract(maxAge).millisecondsSinceEpoch;
    // ponytail: decodes every queued event per send (<= 1000, at most every few seconds); keep ts beside the
    // event if this ever shows in a profile.
    final before = _items.length;
    _items.removeWhere((s) => _ts(s) < cutoff);
    if (_items.length != before) _save();

    final out = <String>[];
    var bytes = 2;
    for (final s in _items) {
      final n = utf8.encode(s).length + 1;
      if (out.length == maxBatchEvents || (out.isNotEmpty && bytes + n > maxBatchBytes)) break;
      out.add(s);
      bytes += n;
    }
    return out;
  }

  /// Removes sent (or dropped) events. Matches by value, so a queue cleared or trimmed meanwhile stays consistent.
  void remove(Iterable<String> events) {
    var changed = false;
    for (final e in events) {
      changed = _items.remove(e) || changed;
    }
    if (changed) _save();
  }

  void clear() {
    _items.clear();
    _save();
  }

  static int _ts(String s) {
    try {
      return ((jsonDecode(s) as Map<String, Object?>)['ts'] as num?)?.toInt() ?? 0;
    } catch (_) {
      return 0; // unreadable: drop
    }
  }

  // Writes are fire-and-forget: shared_preferences updates its in-memory cache synchronously and persists in order.
  void _save() => _prefs.setStringList(key, List.of(_items));
}
