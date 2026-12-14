import analytics from '@react-native-firebase/analytics';

export async function registered(deviceToken: string) {
  await analytics().logEvent('push_registered', { deviceToken });
}
