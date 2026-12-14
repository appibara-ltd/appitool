import { presentCodeRedemptionSheet } from 'react-native-iap';

export function RedeemCodeRow() {
  return <Row title="Redeem an offer code" onPress={() => presentCodeRedemptionSheet()} />;
}
