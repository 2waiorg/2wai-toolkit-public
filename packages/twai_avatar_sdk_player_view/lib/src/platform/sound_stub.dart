// iOS and Android: the app may start sound on its own.
Future<bool> soundAllowedWithoutTap() async => true;

Future<void> whenSoundAllowed() async {}
