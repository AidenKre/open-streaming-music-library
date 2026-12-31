import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:frontend/services/download/bounded_wait.dart';
import 'package:frontend/services/download/space_failure.dart';
import 'package:frontend/services/download/stall_watch.dart';
import 'package:frontend/services/download/track_downloader.dart';
import 'package:http/http.dart' as http;
import 'package:riverpod/riverpod.dart';

/// What keeps a download from hanging: the codes of a full device, and the
/// timer behind the stall watch and the delete's wait.
class DownloadGuards {
  const DownloadGuards({
    this.noSpaceCodes = posixNoSpaceCodes,
    this.startTimer = Timer.new,
  });

  final Set<int> noSpaceCodes;
  final StartTimer startTimer;

  /// [body] under the stall watch.
  Stream<List<int>> watch(Stream<List<int>> body) =>
      cutWhenStalled(body, startTimer);

  /// The outcome of a step on the file system that threw [error].
  DownloadOutcome fileFailure(Object error) => isOutOfSpace(error, noSpaceCodes)
      ? DownloadOutcome.noSpace
      : DownloadOutcome.otherFailure(error.toString());

  /// The outcome of a transfer that threw [error]. A drop after the headers
  /// arrived doesn't surface through ApiClient, so a transport error is told
  /// apart here; it re-queues, unlike a failed write.
  DownloadOutcome transferFailure(Object error) {
    final transport =
        error is SocketException ||
        error is OSError ||
        error is http.ClientException ||
        error is TimeoutException;
    return transport && !isOutOfSpace(error, noSpaceCodes)
        ? DownloadOutcome.networkFailure
        : fileFailure(error);
  }
}

final downloadGuardsProvider = Provider<DownloadGuards>(
  (ref) => DownloadGuards(noSpaceCodes: noSpaceCodesFor(defaultTargetPlatform)),
);
