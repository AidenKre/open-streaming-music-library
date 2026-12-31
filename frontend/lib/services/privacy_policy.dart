import 'package:flutter/services.dart';
import 'package:riverpod/riverpod.dart';

/// The privacy policy's text (Markdown), from the file the README links to,
/// which is built into the app. Needs no sign-in and no server.
final privacyPolicyProvider = FutureProvider<String>(
  (ref) => rootBundle.loadString('assets/PRIVACY.md'),
);
