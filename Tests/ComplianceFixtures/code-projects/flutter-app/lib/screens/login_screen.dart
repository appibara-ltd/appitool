import 'package:google_sign_in/google_sign_in.dart';

Future<void> login() async {
  await GoogleSignIn().signIn();
}
