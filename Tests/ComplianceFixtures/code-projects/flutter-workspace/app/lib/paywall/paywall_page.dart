import 'package:purchases_flutter/purchases_flutter.dart';

class PaywallPage {
  Future<void> buy(Package package) => Purchases.purchasePackage(package);
  Future<void> restore() => Purchases.restorePurchases();
  final terms = 'Terms of Use';
  final privacy = 'Privacy Policy';
}
