/// Loads every font in the app's asset bundle, each under its family in
/// `pubspec.yaml`. Until then a test draws every letter as a square, so a test
/// that measures text or reads a painted picture calls this first: in
/// `setUpAll`, or inside `tester.runAsync`. A loaded font lasts as long as the
/// test process.
Future<void> loadAppFonts() => throw UnimplementedError();
