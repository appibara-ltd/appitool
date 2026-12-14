bool isReviewBuild(int installedBuild, RemoteConfig remoteConfig) {
  final isReviewMode = installedBuild > remoteConfig.getInt('app_build_number');
  if (isReviewMode) {
    return true;
  }
  return false;
}
