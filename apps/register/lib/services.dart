import 'data/product_repository.dart';
import 'data/sale_repository.dart';
import 'domain/checkout.dart';
import 'domain/store.dart';
import 'hardware/hardware.dart';

/// Everything the register screens need, built once at start-up.
/// Tests and the browser preview build it with in-memory parts.
class RegisterServices {
  RegisterServices({
    required this.products,
    required this.sales,
    required this.checkout,
    required this.hardware,
    this.store = demoStore,
  });

  final ProductRepository products;
  final SaleRepository sales;
  final Checkout checkout;
  final HardwareKit hardware;
  final StoreInfo store;
}
