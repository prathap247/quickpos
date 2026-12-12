import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quickpos_register/core/money.dart';

/// Runs the shared money vectors that the API also runs.
void main() {
  final vectors = jsonDecode(
      File('../../packages/core-spec/vectors.json').readAsStringSync())
      as Map<String, dynamic>;
  List<Map<String, dynamic>> cases(String k) =>
      (vectors[k] as List).cast<Map<String, dynamic>>();

  test('GST included in a price', () {
    for (final c in cases('gstIncluded')) {
      expect(gstIncluded(c['priceCents']), c['expected'], reason: '$c');
    }
  });

  test('cash rounds to 5 cents', () {
    for (final c in cases('cashRounding')) {
      expect(roundCash(c['cents']), c['expected'], reason: '$c');
    }
  });

  test('margin on ex-GST sell price', () {
    for (final c in cases('marginPercent')) {
      expect(
          marginBasisPoints(
              priceCents: c['priceCents'],
              costCents: c['costCents'],
              gstFree: c['gstFree']),
          c['expectedBasisPoints'],
          reason: '$c');
    }
  });

  test('below cost check', () {
    for (final c in cases('belowCost')) {
      expect(
          isBelowCost(
              priceCents: c['priceCents'],
              costCents: c['costCents'],
              gstFree: c['gstFree']),
          c['expected'],
          reason: '$c');
    }
  });

  test('formatting and parsing', () {
    expect(formatCents(123456), r'$1,234.56');
    expect(formatCents(-5), r'-$0.05');
    expect(formatBasisPoints(4000), '40.0%');
    expect(formatBasisPoints(-1000), '-10.0%');
    expect(formatBasisPoints(3994), '39.9%');
    expect(parseDollars('4.5'), 450);
    expect(parseDollars(r'$12'), 1200);
    expect(parseDollars('.99'), 99);
    expect(parseDollars('1,000.00'), 100000);
    expect(parseDollars('abc'), isNull);
    expect(parseDollars('1.234'), isNull);
    expect(parseDollars(''), isNull);
  });
}
