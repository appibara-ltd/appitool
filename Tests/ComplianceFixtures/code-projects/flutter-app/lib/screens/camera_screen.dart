import 'package:camera/camera.dart';

class CameraScreen {
  final controller = CameraController(cameras.first, ResolutionPreset.high);
}
