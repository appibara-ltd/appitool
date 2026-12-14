import { CameraView } from 'expo-camera';
import * as Updates from 'expo-updates';

export default function Scan() {
  Updates.checkForUpdateAsync();
  return <CameraView />;
}
