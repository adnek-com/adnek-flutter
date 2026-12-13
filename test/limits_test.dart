import 'dart:convert';

import 'package:adnek_flutter/src/limits.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('clip counts code points like the collector', () {
    expect(clip('abc', 2), 'ab');
    expect(clip('😀😀😀', 2), '😀😀'); // 2 code points, 4 UTF-16 units
    expect(clip('short', 200), 'short');
  });

  test('clipBytes never cuts a multi-byte character', () {
    expect(utf8.encode(clipBytes('ä' * 10, 5)).length, 4);
    expect(clipBytes('abc', 10), 'abc');
  });

  test('cleanProps drops invalid keys and nulls, stringifies and bounds values', () {
    final p = cleanProps({
      'plan': 'pro',
      'n': 3,
      'ok': true,
      'bad key': 'x',
      'null': null,
      'long': 'x' * 300,
      'k' * 65: 'too long key',
    })!;
    expect(p.keys, unorderedEquals(['plan', 'n', 'ok', 'long']));
    expect(p['n'], '3');
    expect(p['ok'], 'true');
    expect(p['long']!.length, maxPropValue);
    expect(cleanProps({for (var i = 0; i < 40; i++) 'k$i': i})!.length, maxProps);
    expect(cleanProps({'bad key': 1}), isNull);
  });

  test('slugPath', () {
    expect(slugPath('/Products/Detail'), 'products/detail');
    expect(slugPath('Order History'), 'order-history');
    expect(slugPath('/product/:id'), 'product/id');
    expect(slugPath('  Übersicht & Co. '), 'übersicht-co.');
    expect(slugPath('/'), '');
    expect(slugPath('a//b/'), 'a/b');
  });

  test('scrub removes e-mails and long digit runs but keeps stack addresses', () {
    expect(scrub('user jane.doe+x@example.co.uk failed'), 'user <email> failed');
    expect(scrub('card 4111111111111111 and 123456'), 'card <num> and 123456');
    expect(scrub('#00 abs 0000000000123456 virt 0000000000023456'), '#00 abs 0000000000123456 virt 0000000000023456');
    expect(scrub('at 0x0000000012345678'), 'at 0x0000000012345678');
    expect(scrub('main.dart:1234567:5'), 'main.dart:<num>:5');
  });

  test('isHttpUrl, isMoney, isCurrency, finite', () {
    expect(isHttpUrl('https://example.com/a.pdf'), isTrue);
    expect(isHttpUrl('mailto:a@b.c'), isFalse);
    expect(isHttpUrl('https://${'a' * maxUrl}.com'), isFalse);
    expect(isHttpUrl('https://a.example/${'a' * 2000}'), isTrue);
    expect(isHttpUrl('https://a.example/${'ü' * 1100}'), isFalse, reason: 'UTF-8 bytes count, like the collector');
    expect(isMoney(0), isTrue);
    expect(isMoney(-1), isFalse);
    expect(isMoney(double.nan), isFalse);
    expect(isMoney(2e12), isFalse);
    expect(isCurrency('EUR'), isTrue);
    expect(isCurrency('eur'), isFalse);
    expect(finite(double.infinity), isNull);
    expect(finite(2.5), 2.5);
  });
}
