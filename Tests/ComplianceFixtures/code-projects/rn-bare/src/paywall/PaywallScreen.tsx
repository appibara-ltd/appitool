import Purchases from 'react-native-purchases';

export function PaywallScreen({ pkg }) {
  Purchases.configure({ apiKey: 'appl_aBcDeFgHiJkLmNoPqRsT12' });
  const buy = () => Purchases.purchasePackage(pkg);
  const restore = () => Purchases.restorePurchases();
  return 'Terms of Use';
}
