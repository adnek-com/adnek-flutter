// Client-side mirror of the collector's limits (POST /api/event): an event that breaks a rule is fixed (truncated)
// or dropped here, so one bad event never gets a whole batch rejected.
import 'dart:convert';

const maxBatchEvents = 50;
const maxBatchBytes = 60 * 1024; // the collector rejects bodies over 64 KiB; leave room for brackets and commas
const maxUrl = 2048;
const maxTitle = 512;
const maxName = 200;
const maxProps = 30;
const maxPropValue = 256;
const maxStackBytes = 16 * 1024;
const maxUserId = 200;
const maxItems = 100;
const maxSku = 100;
const maxOrderId = 100;
const maxMoney = 1e12;
const maxQuantity = 1000000;

final _propKey = RegExp(r'^[A-Za-z0-9_.-]{1,64}$');
final _currency = RegExp(r'^[A-Z]{3}$');

/// [s] cut to at most [max] characters (Unicode code points, as the collector counts them).
String clip(String s, int max) {
  if (s.length <= max) return s; // UTF-16 units >= code points
  final runes = s.runes;
  return runes.length <= max ? s : String.fromCharCodes(runes.take(max));
}

/// [s] cut to at most [max] UTF-8 bytes, on a code point boundary.
String clipBytes(String s, int max) {
  final b = utf8.encode(s);
  if (b.length <= max) return s;
  var end = max;
  while (end > 0 && (b[end] & 0xC0) == 0x80) {
    end--; // do not cut inside a multi-byte sequence
  }
  return utf8.decode(b.sublist(0, end));
}

/// Props as the collector accepts them: valid keys only, null values dropped, values as strings of at most 256
/// characters, at most 30 entries. Like the web tracker, an invalid prop is dropped instead of failing the event.
Map<String, String>? cleanProps(Map<String, Object?>? props) {
  if (props == null) return null;
  final out = <String, String>{};
  for (final e in props.entries) {
    if (out.length == maxProps) break;
    final v = e.value;
    if (v == null || !_propKey.hasMatch(e.key)) continue;
    out[e.key] = clip(v.toString(), maxPropValue);
  }
  return out.isEmpty ? null : out;
}

final _slugJunk = RegExp(r'[^\p{L}\p{N}._-]+', unicode: true);
final _edgeDashes = RegExp(r'^-+|-+$');

/// A screen path from a screen name or path: lower case, segments separated by `/`, characters other than letters,
/// digits, `.`, `_` and `-` become `-`. `"/Products/Detail"` → `products/detail`, `"Order History"` →
/// `order-history`.
String slugPath(String name) => name
    .toLowerCase()
    .split('/')
    .map((s) => s.replaceAll(_slugJunk, '-').replaceAll(_edgeDashes, ''))
    .where((s) => s.isNotEmpty)
    .join('/');

final _email = RegExp(r'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}');
// Digit runs of 7+ (phone, card, account numbers). Not after 0x / abs / virt: addresses in obfuscated stack traces
// are needed for symbolication.
final _digits = RegExp(r'(?<!0x)(?<!abs )(?<!virt )\b\d{7,}\b');

/// [s] with e-mail addresses and long digit runs replaced. The collector scrubs as well; this keeps them off the wire.
String scrub(String s) => s.replaceAll(_email, '<email>').replaceAll(_digits, '<num>');

/// An absolute http(s) URL of at most [maxUrl] UTF-8 bytes (the collector counts bytes).
bool isHttpUrl(String s) {
  if (utf8.encode(s).length > maxUrl) return false;
  final u = Uri.tryParse(s);
  return u != null && (u.scheme == 'http' || u.scheme == 'https') && u.host.isNotEmpty;
}

/// A valid amount: finite, 0 to 10^12.
bool isMoney(num v) => v.isFinite && v >= 0 && v <= maxMoney;

bool isCurrency(String s) => _currency.hasMatch(s);

/// A finite number for JSON (jsonEncode throws on NaN and infinity), else null.
num? finite(num? v) => v != null && v.isFinite ? v : null;

/// Whether [key] is a valid prop key (`[A-Za-z0-9_.-]{1,64}`).
bool isPropKey(String key) => _propKey.hasMatch(key);

/// [url] without an `adnek_xd` query parameter and, with [vid], with `adnek_xd=<vid>.<unix seconds in base 36>`: the
/// web tracker's cross-domain hand-off, which it accepts for 2 minutes. A URL that is not http(s) comes back as is.
String crossDomainUrl(String url, String? vid, DateTime now) {
  final colon = url.indexOf(':');
  final scheme = colon < 0 ? '' : url.substring(0, colon).toLowerCase();
  if (scheme != 'http' && scheme != 'https') return url;
  final hash = url.indexOf('#');
  final base = hash < 0 ? url : url.substring(0, hash);
  final fragment = hash < 0 ? '' : url.substring(hash);
  final q = base.indexOf('?');
  final params = [
    if (q >= 0) ...base.substring(q + 1).split('&').where((p) => p.isNotEmpty && p.split('=').first != 'adnek_xd'),
    if (vid != null) 'adnek_xd=$vid.${(now.millisecondsSinceEpoch ~/ 1000).toRadixString(36)}',
  ];
  return (q < 0 ? base : base.substring(0, q)) + (params.isEmpty ? '' : '?${params.join('&')}') + fragment;
}
