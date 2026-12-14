import { Linking } from 'react-native';

export function HomeScreen() {
  useEffect(() => {
    Linking.openURL('itms-apps://apps.apple.com/app/id1234567890?action=write-review');
  }, []);
  return <Feed />;
}
