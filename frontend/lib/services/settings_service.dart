import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/app_settings.dart';
import 'package:frontend/services/edit_sync_mutex.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

export 'package:frontend/services/app_settings.dart';

/// Shown when this device's saved preferences could not be read.
const settingsUnreadableMessage =
    "This device's saved settings could not be read.";

/// Shown when [SettingsNotifier.set] failed; the old value then stays.
const settingNotSavedMessage = "Couldn't save this setting.";

/// Loads and changes [AppSettings]. The device-only settings go through [set];
/// the stream quality, whose default is the server's, has its own methods.
class SettingsNotifier extends AsyncNotifier<AppSettings> {
  static const _streamQualityKey = 'settings.streamQuality';

  /// Hard cap on a single backend-sync attempt. The reconciliation runs
  /// asynchronously after [build] returns, so this bounds only how long one
  /// network attempt delays the follow-up state update before we fall back
  /// to the cached pref.
  @visibleForTesting
  static Duration backendSyncTimeout = const Duration(seconds: 3);

  /// Test seam: completes when the post-build backend reconciliation
  /// settles (success or swallowed failure). Tests await this to assert on
  /// the final state without races against the unawaited sync.
  @visibleForTesting
  Future<void> get debugBackendSyncDone => _syncDone.future;
  Completer<void> _syncDone = Completer<void>();

  @override
  Future<AppSettings> build() async {
    final SharedPreferences prefs;
    final AppSettings local;
    try {
      prefs = await ref.read(sharedPreferencesProvider.future);
      local = _read(prefs);
    } catch (e) {
      // The screen shows a fixed sentence.
      developer.log(
        'settings not loaded: ${e.runtimeType}',
        name: 'SettingsNotifier',
      );
      rethrow;
    }

    // Publish local prefs immediately so consumers (download default,
    // restored playback quality, settings UI) don't sit on the `original`
    // fallback while the backend sync is in flight. The backend remains
    // the source of truth for stream quality and is reconciled below.
    _syncDone = Completer<void>();
    unawaited(Future.microtask(() => _reconcileFromBackend(prefs, local)));
    return local;
  }

  Future<void> _reconcileFromBackend(
    SharedPreferences prefs,
    AppSettings initial,
  ) async {
    try {
      // The container may be gone before this microtask runs.
      if (!ref.mounted) return;
      final reconciled = await _syncQualityFromBackend(initial, prefs);
      if (!ref.mounted) return;
      if (identical(reconciled, initial) || reconciled == initial) return;
      // If the user changed stream quality while the sync was in flight,
      // their choice wins — drop the late backend value.
      final current = state.value;
      if (current == null) return;
      if (current.persistedStreamQuality != initial.persistedStreamQuality) {
        return;
      }
      // A backend reconcile is a silent sync — clear any pending change-kind so
      // the QueuePlayer's streamQualityProvider listener doesn't mistake
      // it for a user-initiated full/temporary change and rebuild the playlist.
      state = AsyncData(
        current.withStreamQuality(
          persisted: reconciled.persistedStreamQuality,
          temporary: current.temporaryStreamQuality,
        ),
      );
    } finally {
      if (!_syncDone.isCompleted) _syncDone.complete();
    }
  }

  AppSettings _read(SharedPreferences prefs) {
    final stream = prefs.getString(_streamQualityKey);
    return AppSettings.stored(
      prefs,
      persistedStreamQuality: isValidQuality(stream)
          ? stream!
          : originalQuality,
    );
  }

  /// Fetches the authoritative stream quality from the backend and folds it
  /// into [local], returning the merged settings. Like every network runner
  /// it first awaits a verified connection, so it never asks (or adopts a
  /// setting from) a server the binding hasn't verified; only this
  /// background reconcile waits, `build()` already returned [local].
  /// On any failure (no URL, offline, gate closed, timeout, network error,
  /// invalid response), returns [local] unchanged. Persists the fetched
  /// value so offline restarts use it.
  Future<AppSettings> _syncQualityFromBackend(
    AppSettings local,
    SharedPreferences prefs,
  ) async {
    if (!ref.read(hasSessionProvider)) return local;
    // Skip when offline — the request would just fail. The cached value in
    // SharedPreferences remains in effect; next online startup will refresh.
    if (ref.read(offlineModeProvider)) return local;
    try {
      // A later user choice or a reset must win over this late answer.
      final storedBefore = prefs.getString(_streamQualityKey);
      final generation = ref.read(localResetServiceProvider).generation;
      await ref.read(serverBindingGateProvider).awaitVerified();
      if (!ref.mounted || ref.read(offlineModeProvider)) return local;
      // Single-attempt policy bounded by backendSyncTimeout: a slow or
      // unreachable backend must not strand the reconcile forever, and
      // exhaustion still goes through the offline hook so a real outage
      // flips the app into offline mode like any other GET would.
      final data = await ref.read(apiClientProvider).getJson(
        ['settings', 'quality'],
        policy: RetryPolicy.noRetry.copyWith(
          perAttemptTimeout: backendSyncTimeout,
        ),
      );
      final quality = data['quality'] as String?;
      if (!isValidQuality(quality)) return local;
      if (!ref.mounted ||
          ref.read(localResetServiceProvider).generation != generation ||
          prefs.getString(_streamQualityKey) != storedBefore) {
        return local;
      }
      await prefs.setString(_streamQualityKey, quality as String);
      if (local.persistedStreamQuality == quality) return local;
      // Intentionally do NOT set streamQualityChangeKind so the
      // QueuePlayer doesn't attempt a playlist rebuild at startup.
      return local.withStreamQuality(persisted: quality);
    } catch (e) {
      developer.log(
        'Could not sync quality from backend: $e',
        name: 'SettingsNotifier',
      );
      return local;
    }
  }

  /// Current settings, or the default fallback when state hasn't loaded yet.
  AppSettings get _current => state.value ?? const AppSettings();

  /// The last [set], done or failed.
  Future<void> _lastWrite = Future.value();

  /// Stores [value] on this device, then shows it. Calls run one after
  /// another, so the last one made is the one kept. Throws when the value was
  /// not saved; the old one then stays.
  Future<void> set<T extends Object>(Setting<T> setting, T value) {
    final write = _lastWrite.then((_) => _set(setting, value));
    _lastWrite = write.then((_) {}, onError: (_) {});
    return write;
  }

  Future<void> _set<T extends Object>(Setting<T> setting, T value) async {
    // Before the others are read, they would be shown at their defaults.
    await future;
    final prefs = await ref.read(sharedPreferencesProvider.future);
    await setting.write(prefs, value);
    if (ref.mounted) state = AsyncData(_current.withValue(setting, value));
  }

  /// Changes of the default stream quality, sent one after another.
  final _defaultChanges = AsyncMutex();

  /// How many qualities were chosen for this session.
  int _sessionChoices = 0;

  /// Sends [quality] to the backend as the new default. On success, persists to
  /// SharedPreferences and updates state; a quality for this session chosen
  /// before this call ends, a later one stays. Calls run one after another, so
  /// the last one made is the one kept.
  /// On PUT failure, leaves state and prefs unchanged (the old default stays
  /// the default) and rethrows: a refused default is not shown as the
  /// default.
  Future<void> setStreamQualityFull(String quality) async {
    if (!isValidQuality(quality)) {
      throw ArgumentError('invalid stream quality: $quality');
    }

    // Both as of the choice, not of its turn.
    final generation = ref.read(localResetServiceProvider).generation;
    final sessionChoices = _sessionChoices;
    // A reset or a log-out since then wins over a change that still waits and
    // over a late answer (as the reconcile does).
    bool isOutdated() =>
        !ref.mounted ||
        ref.read(localResetServiceProvider).generation != generation;
    await _defaultChanges.run(() async {
      if (isOutdated()) return;
      // PUT first; only persist on success. A failed PUT must not leave prefs
      // ahead of the backend — that breaks cross-device sync.
      await _sendDefaultQuality(quality);
      if (isOutdated()) return;
      final prefs = await ref.read(sharedPreferencesProvider.future);
      await prefs.setString(_streamQualityKey, quality);
      final isSessionChoiceNewer = _sessionChoices != sessionChoices;
      state = AsyncData(
        _current.withStreamQuality(
          persisted: quality,
          temporary: isSessionChoiceNewer
              ? _current.temporaryStreamQuality
              : null,
          changeKind: isSessionChoiceNewer
              ? _current.streamQualityChangeKind
              : QualityChangeKind.full,
        ),
      );
    });
  }

  Future<void> _sendDefaultQuality(String quality) async {
    try {
      await ref
          .read(apiClientProvider)
          .putJson(
            ['settings', 'quality'],
            body: {'quality': quality},
            retry: true,
          );
    } catch (e) {
      developer.log(
        'Failed to update backend quality: $e',
        name: 'SettingsNotifier',
      );
      rethrow;
    }
  }

  /// Sets [quality] for this session only — not persisted to prefs and reverts
  /// on app restart. Only rebuilds the current playlist source (cheap).
  void setStreamQualityTemporary(String quality) {
    if (!isValidQuality(quality)) {
      throw ArgumentError('invalid stream quality: $quality');
    }
    _sessionChoices++;
    state = AsyncData(
      _current.withStreamQuality(
        persisted: _current.persistedStreamQuality,
        temporary: quality,
        changeKind: QualityChangeKind.temporary,
      ),
    );
  }
}

final settingsProvider = AsyncNotifierProvider<SettingsNotifier, AppSettings>(
  SettingsNotifier.new,
);

extension SettingOrDefault on AsyncValue<AppSettings> {
  /// The value of [setting]; its default until the settings are read, and when
  /// they cannot be.
  T get<T extends Object>(Setting<T> setting) =>
      (value ?? const AppSettings()).get(setting);
}

/// Whether a stream-quality default can be set now: the only quality setting
/// whose change calls the server (its PUT pre-transcodes); offline the PUT
/// would retry and fail. Download quality is saved on this device only, and
/// the session-only stream quality is kept in memory only, so both stay
/// usable offline. The rule lives here; the stream choice sheet only shows
/// it.
final canChangeServerQualityProvider = Provider<bool>(
  (ref) => !ref.watch(offlineModeProvider),
);

/// Synchronous read of the current effective stream quality (temporary takes
/// precedence over persisted). Falls back to `original` only while the
/// SharedPreferences read is in flight — once [SettingsNotifier.build]
/// returns, the local pref is published and the backend reconciliation
/// runs asynchronously without holding this provider on `original`.
final streamQualityProvider = Provider<String>((ref) {
  final settings = ref.watch(settingsProvider).value;
  return settings?.streamQuality ?? originalQuality;
});

/// The kind of the most recent stream quality change — `null` on first load.
final streamQualityChangeKindProvider = Provider<QualityChangeKind?>((ref) {
  return ref.watch(settingsProvider).value?.streamQualityChangeKind;
});

final downloadQualityProvider = Provider<String>(
  (ref) => ref.watch(settingsProvider).get(Setting.downloadQuality),
);
