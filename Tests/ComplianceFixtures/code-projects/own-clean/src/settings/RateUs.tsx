import { Linking } from 'react-native';

export function RateUsRow() {
  return <Row title="Rate us" onPress={() => Linking.openURL('itms-apps://apps.apple.com/app/id1234567890?action=write-review')} />;
}
