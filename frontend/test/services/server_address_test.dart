import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/providers/https_required_provider.dart';
import 'package:frontend/services/session/server_address.dart';
import 'package:riverpod/riverpod.dart';

/// Typed text, the cleaned address, and whether an Apple platform takes it.
const _table = [
  ('music.example.com', 'https://music.example.com', true),
  ('  music.example.com/  ', 'https://music.example.com', true),
  ('localhost:8000', 'https://localhost:8000', true),
  ('192.168.1.5:8000', 'https://192.168.1.5:8000', true),
  ('https://music.example.com//', 'https://music.example.com', true),
  ('https://music.example.com/osml/', 'https://music.example.com/osml', true),
  ('http://localhost', 'http://localhost', true),
  ('http://localhost:8000/', 'http://localhost:8000', true),
  ('HTTP://LocalHost:8000', 'HTTP://LocalHost:8000', true),
  ('http://127.0.0.1:8000', 'http://127.0.0.1:8000', true),
  ('http://[::1]:8000', 'http://[::1]:8000', true),
  ('ftp://music.example.com', 'ftp://music.example.com', true),
  ('http://music.example.com', 'http://music.example.com', false),
  ('HTTP://music.example.com', 'HTTP://music.example.com', false),
  (' http://192.168.1.5:8000/ ', 'http://192.168.1.5:8000', false),
  ('http://localhost.example.com', 'http://localhost.example.com', false),
  ('http://localhost@example.com', 'http://localhost@example.com', false),
  ('http://127.0.0.1.example.com', 'http://127.0.0.1.example.com', false),
  ('http://127.0.0.2', 'http://127.0.0.2', false),
  ('http://[::2]:8000', 'http://[::2]:8000', false),
  ('http://[not-an-address', 'http://[not-an-address', false),
];

void main() {
  test('typed addresses on an iPhone', () {
    _expectTable(TargetPlatform.iOS, apple: true);
  });
  test('typed addresses on a Mac', () {
    _expectTable(TargetPlatform.macOS, apple: true);
  });
  test('typed addresses on Android', () {
    _expectTable(TargetPlatform.android, apple: false);
  });
  test('typed addresses on Linux', () {
    _expectTable(TargetPlatform.linux, apple: false);
  });
  test('typed addresses on Windows', () {
    _expectTable(TargetPlatform.windows, apple: false);
  });
}

void _expectTable(TargetPlatform platform, {required bool apple}) {
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  final container = ProviderContainer();
  addTearDown(container.dispose);
  final requiresHttps = container.read(httpsRequiredProvider);
  expect(requiresHttps, apple);
  for (final (typed, cleaned, takenByApple) in _table) {
    expect(
      cleanServerAddress(typed, requiresHttps: requiresHttps),
      !apple || takenByApple ? cleaned : null,
      reason: typed,
    );
  }
}
