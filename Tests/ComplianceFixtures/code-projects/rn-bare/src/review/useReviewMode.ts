import { nativeBuildVersion } from 'expo-application';

export function useReviewMode(remoteConfig) {
  const isReviewMode =
    Number(nativeBuildVersion) >
    remoteConfig.appBuildNumber;
  if (isReviewMode) {
    return 'reviewer';
  }
  return 'everyone';
}
