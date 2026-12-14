import InAppReview from 'react-native-in-app-review';

export function OnboardingScreen() {
  InAppReview.RequestInAppReview();
  return null;
}
