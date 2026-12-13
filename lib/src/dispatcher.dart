import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'queue.dart';

/// Sends the queue in batches, one request at a time, and handles the collector's answers (wire protocol v1):
/// 2xx done; 400 drop the events the problem body lists as invalid and resend the rest (without that list: each
/// event once alone, then drop the failing ones); 413 split; 429 wait for
/// Retry-After; 5xx and network errors keep the queue and back off exponentially (2 s to 5 min, with jitter).
class Dispatcher {
  Dispatcher({
    required this.queue,
    required this.client,
    required this.url,
    required this.headers,
    required this.prepare,
    required this.log,
    DateTime Function()? now,
    Random? random,
  }) : _now = now ?? DateTime.now,
       _random = random ?? Random();

  final EventQueue queue;
  final http.Client client;
  final Uri url;
  final Map<String, String> headers;

  /// Applied to each event right before sending (consent revoked after queueing).
  final String Function(String) prepare;
  final void Function(String) log;
  final DateTime Function() _now;
  final Random _random;

  static const minBackoff = Duration(seconds: 2);
  static const maxBackoff = Duration(minutes: 5);
  static const timeout = Duration(seconds: 20);

  Future<void>? _running;
  int _failures = 0;
  Timer? _retry;

  /// While set and in the future, automatic sends wait (backoff or Retry-After).
  DateTime? blockedUntil;

  /// Sends until the queue is empty or a request fails. [force] ignores a running backoff. Concurrent calls share
  /// the running send.
  Future<void> flush({bool force = false}) {
    final b = blockedUntil;
    if (!force && b != null && _now().isBefore(b)) return Future.value();
    return _running ??= _run().whenComplete(() => _running = null);
  }

  void dispose() => _retry?.cancel();

  Future<void> _run() async {
    while (true) {
      final batch = queue.batch(_now());
      if (batch.isEmpty || !await _send(batch)) return;
    }
  }

  /// Sends [batch]; false stops the run (the queue is kept and a retry is scheduled).
  Future<bool> _send(List<String> batch) async {
    final res = await _post(batch);
    final status = res?.statusCode ?? 0;
    if (status >= 200 && status < 300) {
      _succeeded(batch);
      return true;
    }
    switch (status) {
      case 400 when batch.length > 1:
        final invalid = _invalid(res?.body, batch.length);
        if (invalid == null) {
          log('400 without a list of invalid events, sending them one by one: ${res?.body}');
          for (final e in batch) {
            if (!await _send([e])) return false;
          }
          return true;
        }
        // The whole request was rejected: drop the listed events, resend the others at once.
        invalid.forEach((i, detail) => log('dropped an event the collector rejects: $detail\n${batch[i]}'));
        queue.remove([for (final i in invalid.keys) batch[i]]);
        final rest = [
          for (var i = 0; i < batch.length; i++)
            if (!invalid.containsKey(i)) batch[i],
        ];
        return rest.isEmpty || await _send(rest);
      case 400:
      case 413 when batch.length == 1:
        log('dropped an event the collector rejects ($status): ${res?.body}\n${batch.first}');
        queue.remove(batch);
        return true;
      case 413:
        final half = batch.length ~/ 2;
        return await _send(batch.sublist(0, half)) && await _send(batch.sublist(half));
      case 429:
        final secs = int.tryParse(res?.headers['retry-after']?.trim() ?? '');
        _block(secs != null && secs >= 0 ? Duration(seconds: secs) : _backoff());
        return false;
      default:
        _block(_backoff());
        return false;
    }
  }

  /// The `invalid` member of a 400 problem body (`[{index, detail}]`) as index → detail, or null when it is missing,
  /// unreadable or names no event of this batch (then the caller retries one by one, so it cannot loop).
  static Map<int, String>? _invalid(String? body, int length) {
    try {
      final list = (jsonDecode(body ?? '') as Map<String, Object?>)['invalid'] as List<Object?>;
      final out = <int, String>{};
      for (final entry in list.whereType<Map<String, Object?>>()) {
        final i = entry['index'];
        if (i is int && i >= 0 && i < length) out[i] = '${entry['detail'] ?? ''}';
      }
      return out.isEmpty ? null : out;
    } catch (_) {
      return null;
    }
  }

  Future<http.Response?> _post(List<String> batch) async {
    try {
      // `sent`: the device clock at this attempt (fresh per attempt, never queued). The collector shifts each `ts` by
      // server time − sent, so a wrong device clock does not misdate or drop events. Queued events are JSON objects
      // written by the SDK ("{...}"), so the field is put in front without re-encoding.
      final sent = _now().millisecondsSinceEpoch;
      final body = '[${batch.map((e) => '{"sent":$sent,${prepare(e).substring(1)}').join(',')}]';
      final res = await client.post(url, headers: headers, body: body).timeout(timeout);
      log('POST ${batch.length} event(s): ${res.statusCode}');
      return res;
    } catch (e) {
      log('POST failed: $e');
      return null;
    }
  }

  void _succeeded(List<String> batch) {
    queue.remove(batch);
    _failures = 0;
    blockedUntil = null;
  }

  Duration _backoff() {
    _failures++;
    final base = minBackoff * pow(2, min(_failures - 1, 20)).toInt();
    final capped = base > maxBackoff ? maxBackoff : base;
    return capped * (0.5 + _random.nextDouble() * 0.5); // equal jitter
  }

  void _block(Duration d) {
    blockedUntil = _now().add(d);
    log('retrying in ${d.inMilliseconds} ms');
    _retry?.cancel();
    _retry = Timer(d, () => flush(force: true));
  }
}
