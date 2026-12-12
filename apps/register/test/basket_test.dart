import 'package:flutter_test/flutter_test.dart';
import 'package:quickpos_register/domain/basket.dart';
import 'package:quickpos_register/domain/product.dart';

const milk = Product(id: 'milk', name: 'Milk', priceCents: 350, costCents: 260, gstFree: true);
const cola = Product(id: 'cola', name: 'Cola', priceCents: 352, costCents: 160);

void main() {
  test('scanning the same item twice adds to one line', () {
    final b = Basket()..add(milk)..add(milk);
    expect(b.lines, hasLength(1));
    expect(b.lines.single.quantity, 2);
    expect(b.totalCents, 700);
  });

  test('a hand-priced line is not merged with a new scan', () {
    final b = Basket();
    final line = b.add(milk);
    b.setUnitPrice(line.lineId, 300);
    b.add(milk);
    expect(b.lines, hasLength(2));
  });

  test('totals, GST on taxable lines only, profit and cash rounding', () {
    final b = Basket()..add(milk)..add(cola);
    expect(b.totalCents, 702);
    expect(b.gstCents, 32); // 352 / 11
    expect(b.costCents, 420);
    expect(b.profitCents, 702 - 32 - 420);
    expect(b.cashTotalCents, 700);
  });

  test('editing price shows below cost and negative profit', () {
    final b = Basket();
    final line = b.add(cola);
    b.setUnitPrice(line.lineId, 150);
    expect(line.belowCost, isTrue);
    expect(line.marginBp! < 0, isTrue);
    expect(line.priceOverridden, isTrue);
  });

  test('quantity zero removes the line', () {
    final b = Basket();
    final line = b.add(cola);
    b.setQuantity(line.lineId, 0);
    expect(b.isEmpty, isTrue);
  });

  test('price changes in the catalogue do not change a line', () {
    final b = Basket()..add(cola);
    cola.copyWith(priceCents: 999);
    expect(b.lines.single.unitPriceCents, 352);
  });
}
