import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/download/download_guards.dart';
import 'package:frontend/services/download/space_failure.dart';
import 'package:frontend/services/download/track_downloader.dart';
import 'package:http/http.dart' as http;
import 'package:riverpod/riverpod.dart';

FileSystemException _write(int code) =>
    FileSystemException('writeFrom failed', 'f', OSError('', code));

void main() {
  test('28 is no space everywhere but Windows, which has 39 and 112', () {
    for (final platform in TargetPlatform.values) {
      expect(
        noSpaceCodesFor(platform),
        platform == TargetPlatform.windows ? {39, 112} : {28},
      );
    }
  });

  test('only a file system error with a listed code is no space', () {
    expect(isOutOfSpace(_write(28), {28}), isTrue);
    expect(isOutOfSpace(const OSError('', 28), {28}), isTrue);
    expect(isOutOfSpace(_write(13), {28}), isFalse);
    expect(isOutOfSpace(const FileSystemException('gone'), {28}), isFalse);
    expect(
      isOutOfSpace(const SocketException('', osError: OSError('', 28)), {28}),
      isFalse,
    );
    expect(isOutOfSpace(StateError('no'), {28}), isFalse);
  });

  test('a failed transfer is a full device, a drop or a failure', () {
    const guards = DownloadGuards();
    DownloadOutcomeKind kind(Object error) =>
        guards.transferFailure(error).kind;

    expect(kind(_write(28)), DownloadOutcomeKind.noSpace);
    expect(kind(const OSError('', 28)), DownloadOutcomeKind.noSpace);
    for (final drop in [
      const SocketException('reset'),
      const OSError('reset', 54),
      http.ClientException('closed'),
      TimeoutException('quiet'),
    ]) {
      expect(kind(drop), DownloadOutcomeKind.networkFailure);
    }
    expect(kind(_write(13)), DownloadOutcomeKind.otherFailure);
  });

  test("the app's guards take the codes of its platform", () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(downloadGuardsProvider).noSpaceCodes, {39, 112});
  });
}
