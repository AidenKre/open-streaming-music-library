import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';

/// A conversion target the user picked (or a still-valid preset): the
/// target codec, plus a bitrate when the codec is lossy (null for a lossless
/// target).
@immutable
class ConvertTargetChoice {
  final String codec;
  final int? bitrateKbps;

  const ConvertTargetChoice({required this.codec, required this.bitrateKbps});
}

/// What the conversion flow knows about a track after its fresh sync: the
/// source the confirmation names, the revision the job is based on, and
/// what the server allows.
class ConversionDraft {
  const ConversionDraft({
    required this.uuidId,
    required this.sourceCodec,
    required this.sourceBitrateKbps,
    required this.revision,
    required this.allowedTargets,
    required this.bitratePresets,
  });

  final String uuidId;
  final String? sourceCodec;
  final double? sourceBitrateKbps;
  final int? revision;
  final List<ConversionTargetInfo> allowedTargets;
  final List<int> bitratePresets;

  bool isLossless(String codec) =>
      allowedTargets.firstWhere((t) => t.codec == codec).isLossless;
}

/// The model's verdict on starting a conversion (the rules live
/// here; the view only shows sheets and messages).
sealed class ConversionPrep {
  const ConversionPrep();
}

/// Not possible now; [message] is shown to the user.
final class ConversionRefused extends ConversionPrep {
  const ConversionRefused(this.message);
  final String message;
}

/// The user must pick a target ([ConversionDraft.allowedTargets]).
final class ConversionNeedsTarget extends ConversionPrep {
  const ConversionNeedsTarget(this.draft);
  final ConversionDraft draft;
}

/// A preset target is still allowed: confirm it without asking (Retry).
final class ConversionReady extends ConversionPrep {
  const ConversionReady(this.draft, this.choice);
  final ConversionDraft draft;
  final ConvertTargetChoice choice;
}

/// The conversion rules.
class ConversionService {
  ConversionService(this._ref, {DelayFn delay = Future.delayed})
    : _delay = delay;

  final Ref _ref;
  final DelayFn _delay;

  /// How many times a request that met `database_busy` is sent again (the
  /// server's `job_active` guard makes a repeat harmless).
  static const _busyResends = 2;

  /// Online + not loaded in the player + a fresh completed sync + no pending
  /// edit for the track + the track still exists + the server advertises
  /// convert with an allowed target. A valid preset skips the target pick.
  ///
  /// Never trusts a possibly-stale in-memory track: the revision the job is
  /// based on is only read after the fresh sync.
  Future<ConversionPrep> prepare(
    String uuidId, {
    String? presetCodec,
    int? presetBitrateKbps,
  }) async {
    // Resolve everything reached through the ref up front.
    final syncNotifier = _ref.read(trackSyncProvider.notifier);
    final db = _ref.read(databaseProvider);
    final browse = _ref.read(browseRepositoryProvider);

    if (_ref.read(offlineModeProvider)) {
      return const ConversionRefused(
        "You're offline. Converting needs the server.",
      );
    }
    if (_isLoadedInPlayer(uuidId)) {
      return const ConversionRefused(convertWhilePlayingMessage);
    }
    // Also read before the first wait, for when the ref is
    // disposed by the time the capabilities are checked; while it is alive
    // they are re-read there, so a refresh during the sync counts. Riverpod
    // ignores an unawaited `.future`: an early refusal leaves no stray error.
    final appInfoBeforeSync = _ref.read(appInfoProvider.future);

    final outcome = await syncNotifier.syncFreshForUserAction();
    if (outcome != SyncFreshOutcome.ok) {
      // The server's own sentence when this call's library sync was refused
      // for good (such as an unusable library folder): trying again cannot
      // help. When no sync ran, an earlier sentence is not this call's reason.
      final refusal = outcome == SyncFreshOutcome.refused && _ref.mounted
          ? _ref.read(trackSyncProvider).value?.libraryRefusal
          : null;
      if (refusal != null) return ConversionRefused(refusal);
      return const ConversionRefused(
        "Couldn't sync with the server. Try again.",
      );
    }

    if (await db.pendingWriteMode(uuidId) != null) {
      return const ConversionRefused(
        "Finish syncing this track's pending edit before converting.",
      );
    }

    final current = await browse.getTrack(uuidId);
    if (current == null) {
      return const ConversionRefused(
        'This track is no longer in your library.',
      );
    }

    final appInfo = await (_ref.mounted
        ? _ref.read(appInfoProvider.future)
        : appInfoBeforeSync);
    if (!_advertisesConvert(appInfo)) {
      return const ConversionRefused(
        "This server doesn't support conversion.",
      );
    }
    final allowedTargets = appInfo.conversion.allowedFor(current.codec);
    if (allowedTargets.isEmpty) {
      return const ConversionRefused(
        'No conversion targets are available for this track.',
      );
    }

    final draft = ConversionDraft(
      uuidId: current.uuidId,
      sourceCodec: current.codec,
      sourceBitrateKbps: current.bitrateKbps,
      revision: current.revision,
      allowedTargets: allowedTargets,
      bitratePresets: appInfo.conversion.bitratePresets,
    );
    final choice = _presetChoice(
      allowedTargets,
      appInfo.conversion.bitratePresets,
      presetCodec,
      presetBitrateKbps,
    );
    return choice == null
        ? ConversionNeedsTarget(draft)
        : ConversionReady(draft, choice);
  }

  /// Enqueue the confirmed conversion. Null when enqueued, else the message
  /// to show (the player-loaded rule is re-checked here).
  Future<String?> submit(
    ConversionDraft draft,
    ConvertTargetChoice choice,
  ) async {
    // Re-checked: playback may have started while the sheets were open.
    if (_isLoadedInPlayer(draft.uuidId)) return convertWhilePlayingMessage;
    final jobsNotifier = _ref.read(conversionJobsProvider.notifier);
    for (var resends = 0; ; resends++) {
      try {
        await jobsNotifier.enqueue(
          uuidId: draft.uuidId,
          targetCodec: choice.codec,
          // Lossless targets never carry a bitrate (the server 422s one).
          targetBitrateKbps: draft.isLossless(choice.codec)
              ? null
              : choice.bitrateKbps,
          baseRevision: draft.revision,
        );
        return null;
      } catch (e) {
        if (e is ApiException &&
            e.errorCode == databaseBusyCode &&
            resends < _busyResends) {
          // The server's own wait; its busy answer always carries one. A wait
          // past the client's cap is not waited: the busy sentence shows.
          final wait = e.retryAfter ?? const Duration(seconds: 1);
          if (wait <= RetryPolicy.standard.maxRetryAfter) {
            await _delay(wait);
            // Playback may have started during the wait.
            if (_isLoadedInPlayer(draft.uuidId)) {
              return convertWhilePlayingMessage;
            }
            continue;
          }
        }
        if (e is ApiException && e.errorCode == 'job_active') {
          // Surface the job that's already running for this track.
          unawaited(jobsNotifier.refreshAll());
        }
        return conversionErrorMessage(e);
      }
    }
  }

  /// Cancel [jobId]. Null when cancelled, else the message to show.
  Future<String?> cancel(int jobId) async {
    try {
      await _ref.read(conversionJobsProvider.notifier).cancel(jobId);
      return null;
    } catch (_) {
      return "Couldn't cancel the conversion. Try again.";
    }
  }

  /// Hide the failed job [jobId] from the Conversions page, also after a
  /// restart.
  Future<void> dismiss(int jobId) =>
      _ref.read(conversionJobsProvider.notifier).dismiss(jobId);

  /// Read the server's list of conversions again (the Conversions page's
  /// Retry after a read that failed).
  Future<void> refreshAll() =>
      _ref.read(conversionJobsProvider.notifier).refreshAll();

  /// TEMPORARY GUARD -- NOT A PERMANENT FIX. Converting the track this
  /// device is playing swaps its master file mid-stream: the player keeps
  /// issuing byte-range requests for offsets in the OLD file, which the
  /// server then answers from the NEW one (416s, or bytes from the middle of
  /// a different encoding -> noise/skips). Refusing to convert the current
  /// track (playing or paused -- a paused track resumes with more range
  /// requests) covers the common case only. It does NOT cover: another
  /// device streaming the track, a job queued before playback started, the
  /// player's preloaded next track, or master-file tag edits (same
  /// swap problem). The real fix is versioned stream URLs (`?v=<revision>`,
  /// server rejects stale versions) plus the player reloading the current
  /// source when its revision changes. Remove this guard once that lands.
  bool _isLoadedInPlayer(String uuidId) =>
      _ref.read(currentTrackProvider)?.uuidId == uuidId;
}

/// Whether the per-track "Convert…" entry should be offered at all: online,
/// the server advertises the `convert` track action, and at least one target
/// is allowed for this track's source codec. (A pending edit is NOT checked
/// here -- [ConversionService.prepare] gates on it after a fresh sync, since
/// the local pending state can be stale.)
bool canConvertTrack({
  required bool isOffline,
  required AppInfo? appInfo,
  required String? codec,
}) {
  if (isOffline || appInfo == null) return false;
  if (!_advertisesConvert(appInfo)) return false;
  return appInfo.conversion.allowedFor(codec).isNotEmpty;
}

bool _advertisesConvert(AppInfo appInfo) =>
    appInfo.entity('track')?.actions.contains('convert') ?? false;

@visibleForTesting
const convertWhilePlayingMessage =
    'This track is loaded in the player. Stop or skip it before converting.';

/// [presetCodec]/[presetBitrateKbps] as a choice, if still valid for this
/// track and server; null means "ask the user".
ConvertTargetChoice? _presetChoice(
  List<ConversionTargetInfo> allowed,
  List<int> presets,
  String? presetCodec,
  int? presetBitrateKbps,
) {
  if (presetCodec == null) return null;
  final target = allowed.where((t) => t.codec == presetCodec).firstOrNull;
  if (target == null) return null;
  if (target.isLossless) {
    return ConvertTargetChoice(codec: target.codec, bitrateKbps: null);
  }
  if (presetBitrateKbps == null || !presets.contains(presetBitrateKbps)) {
    return null;
  }
  return ConvertTargetChoice(
    codec: target.codec,
    bitrateKbps: presetBitrateKbps,
  );
}

/// The text for a 409 `pending_recovery`. The server tried to finish the
/// earlier change before it answered and looks again at its next start, so
/// trying again sooner does not help. Where it knows the job's own sentence
/// it sends it as `message`.
String _pendingRecoveryMessage(ApiException error) {
  final message = error.details?['message'];
  if (message is String && message.isNotEmpty) return message;
  return 'The server has not finished an earlier change to this track. '
      'The server checks this track at its next start.';
}

/// The text for a 409 `track_pending_deletion`: the server's own sentence
/// when it sent one, else the same words.
String _pendingDeletionMessage(ApiException error) {
  final message = error.details?['message'];
  if (message is String && message.isNotEmpty) return message;
  return 'This track is being deleted.';
}

/// User-facing text for a failed `POST /jobs`. Never shows the raw
/// `ApiException(...)` string.
String conversionErrorMessage(Object error) {
  if (error is NetworkException) {
    return "Couldn't reach the server. Try again.";
  }
  if (error is! ApiException) return 'Could not start the conversion.';
  switch (error.statusCode) {
    case 409:
      return switch (error.errorCode) {
        'job_active' => 'A conversion for this track is already in progress.',
        'target_exists' when error.details?['taken_by'] == 'track' =>
          "Another track is recorded at the converted file's location.",
        'target_exists' =>
          "A file already exists at the converted file's location.",
        'pending_recovery' => _pendingRecoveryMessage(error),
        'track_pending_deletion' => _pendingDeletionMessage(error),
        _ => 'This track changed on the server. Try again.',
      };
    case 404:
      return 'Track or its file was not found on the server.';
    case 507:
      return switch (error.errorCode) {
        'free_space_unknown' => 'Could not start the conversion. Try again later.',
        _ => 'Not enough disk space on the server.',
      };
    case 503:
      return error.finalRefusalMessage ??
          'The server is busy. Try again in a moment.';
    case 422:
      final detail = error.detailMessage;
      return detail != null
          ? "Can't convert: $detail"
          : 'The server rejected this conversion.';
    default:
      return 'Could not start the conversion.';
  }
}

final conversionServiceProvider = Provider<ConversionService>(
  ConversionService.new,
);
