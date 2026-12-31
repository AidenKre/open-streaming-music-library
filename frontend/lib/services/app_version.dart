import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:riverpod/riverpod.dart';

@visibleForTesting
const appVersionChannel = MethodChannel('aiden_music/app_version');

/// The installed app's own version and build number, as its bundle has them.
/// Null means unknown.
class AppVersion {
  const AppVersion({this.version, this.buildNumber});

  final String? version;
  final String? buildNumber;
}

/// Asked of the native side on iPhone, iPad and Mac only; unknown elsewhere.
/// Needs no sign-in and no server. Never fails.
final appVersionProvider = FutureProvider<AppVersion>((ref) async {
  // A browser on an Apple device reports iOS or macOS too.
  if (kIsWeb) return const AppVersion();
  return switch (defaultTargetPlatform) {
    TargetPlatform.iOS || TargetPlatform.macOS => await _readFromBundle(),
    _ => const AppVersion(),
  };
});

Future<AppVersion> _readFromBundle() async {
  try {
    final answer = await appVersionChannel.invokeMethod<Object?>('read');
    if (answer is Map) {
      return AppVersion(
        version: _known(answer['version']),
        buildNumber: _known(answer['build']),
      );
    }
  } catch (e) {
    developer.log('app version not read: ${e.runtimeType}', name: 'AppVersion');
  }
  return const AppVersion();
}

String? _known(Object? value) =>
    value is String && value.trim().isNotEmpty ? value : null;
