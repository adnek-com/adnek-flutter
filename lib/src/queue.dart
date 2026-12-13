import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'limits.dart';

/// Runs a shared_preferences write. A failure (storage full, blocked in the browser) is logged, never thrown: with
/// `Adnek.captureErrors` an uncaught one would be reported as an exception event, whose write fails again.
void persist(Future<bool> Function() write, void Function(String) log) =>
    unawaited(Future.sync(write).then<void>((_) {}, onError: (Object e) => log('could not store: $e')));

/// Bounded event queue: encoded events, oldest first, in shared_preferences (in memory only without prefs). Over
/// [maxEvents] or [maxBytes] the oldest events are dropped; events older than [maxAge] are dropped before sending (the
/// collector rejects them anyway). Changes are written at most once per [writeDelay] and on [save].
class EventQueue {
  EventQueue(this._prefs, {void Function(String)? log, this.maxEvents = 1000, this.maxBytes = 500 * 1024})
    : _log = log ?? _ignore,
      _items = List.of(_prefs?.getStringList(key) ?? const <String>[]);

  static const key = 'adnek.queue';
  static const maxAge = Duration(hours: 24);
  static const writeDelay = Duration(seconds: 1);

  final SharedPreferences? _prefs;
  final void Function(String) _log;
  final int maxEvents;

  /// Bound on the stored size (shared_preferences is loaded into memory at app start and rewritten as a whole).
  final int maxBytes;
  final List<String> _items;
  Timer? _write;
  bool _closed = false;

  int get length => _items.length;
  List<String> get items => List.unmodifiable(_items);
  bool contains(String event) => _items.contains(event);

  void add(String event) {
    _items.add(event);
    var bytes = _items.fold<int>(0, (n, s) => n + s.length);
    while (_items.length > maxEvents || (bytes > maxBytes && _items.length > 1)) {
      bytes -= _items.removeAt(0).length;
    }
    _changed();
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
    if (_items.length != before) _changed();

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
    if (changed) _changed();
  }

  void clear() {
    _items.clear();
    _changed();
  }

  /// Replaces every event by [f] of it and writes at once.
  void rewrite(String Function(String) f) {
    _items.setAll(0, [for (final e in _items) f(e)]);
    save();
  }

  /// Writes the queue now (the app goes to the background).
  void save() {
    _write?.cancel();
    _write = null;
    final p = _prefs;
    if (_closed || p == null) return;
    persist(() => p.setStringList(key, List.of(_items)), _log);
  }

  /// Writes pending changes; later changes are not written, so a disposed SDK never overwrites a newer one's queue.
  void close() {
    save();
    _closed = true;
  }

  void _changed() => _write ??= Timer(writeDelay, save);

  static void _ignore(String _) {}

  static int _ts(String s) {
    try {
      return ((jsonDecode(s) as Map<String, Object?>)['ts'] as num?)?.toInt() ?? 0;
    } catch (_) {
      return 0; // unreadable: drop
    }
  }
}
