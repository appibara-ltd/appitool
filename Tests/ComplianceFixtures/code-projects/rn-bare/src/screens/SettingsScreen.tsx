import InAppReview from 'react-native-in-app-review';

export function SettingsScreen() {
  const rate = () => InAppReview.RequestInAppReview();
  return null;
}
