import analytics from '@react-native-firebase/analytics';

export async function logIn(email: string, password: string) {
  await analytics().logEvent('login_attempt', { email, password });
  return api.signIn(email, password);
}
