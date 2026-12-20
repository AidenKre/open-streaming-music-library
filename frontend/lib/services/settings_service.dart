import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Whether a stream quality change is persistent or session-only.
enum QualityChangeKind { full, temporary }

/// Which of the two colour sets the app draws.
enum AppThemeChoice { dark, light }

/// How album covers are drawn inside the app; the system's playback artwork
/// stays the original picture whatever is chosen.
enum CoverStyle { mutedColors, themeInks, unmutedColors, plain }

/// User-tweakable settings backed by `SharedPreferences`.
///
/// Two presets are tracked: the quality used when streaming a track from the
/// server, and the quality used when permanently downloading a track. Changing
/// the download quality does NOT redownload existing local files — it only
/// affects future downloads.
///
/// Stream quality additionally supports a *temporary* override that is
/// session-only (not persisted) and reverts on app restart.
class AppSettings {
  /// Stream quality persisted to SharedPreferences.
  final String persistedStreamQuality;

  /// Session-only stream quality override. Reverts on restart.
  final String? temporaryStreamQuality;

  /// Tracks what kind of change last updated the stream quality, so the
  /// QueuePlayer can decide how much of the playlist to rebuild.
  final QualityChangeKind? streamQualityChangeKind;

  final String downloadQuality;

  /// Global "don't notify" pref for the stale-download warning.
  /// Pure-prefs mutator, same shape as `downloadQuality` -- no backend
  /// reconcile.
  final bool notifyStaleDownloads;

  /// Device setting "Import without review" (uploads): copied into each new
  /// upload run when the selection is made. Pure-prefs, like
  /// [notifyStaleDownloads].
  final bool importWithoutReview;

  final AppThemeChoice theme;

  /// The user's rain switch. Reduce motion and battery saver also keep rain
  /// off, without changing this value.
  final bool rain;

  /// The user's own switch; the operating system's setting is not folded in.
  final bool reduceMotion;

  final bool batterySaver;

  final CoverStyle coverStyle;

  const AppSettings({
    required this.persistedStreamQuality,
    required this.downloadQuality,
    this.notifyStaleDownloads = true,
    this.importWithoutReview = false,
    this.theme = AppThemeChoice.dark,
    this.rain = true,
    this.reduceMotion = false,
    this.batterySaver = false,
    this.coverStyle = CoverStyle.mutedColors,
    this.temporaryStreamQuality,
    this.streamQualityChangeKind,
  });

  /// Effective stream quality: temporary override takes precedence.
  String get streamQuality => temporaryStreamQuality ?? persistedStreamQuality;

  AppSettings copyWith({
    String? persistedStreamQuality,
    String? downloadQuality,
    bool? notifyStaleDownloads,
    bool? importWithoutReview,
    AppThemeChoice? theme,
    bool? rain,
    bool? reduceMotion,
    bool? batterySaver,
    CoverStyle? coverStyle,
    String? temporaryStreamQuality,
    QualityChangeKind? streamQualityChangeKind,
    bool clearTemporary = false,
    bool clearStreamQualityChangeKind = false,
  }) {
    return AppSettings(
      persistedStreamQuality:
          persistedStreamQuality ?? this.persistedStreamQuality,
      downloadQuality: downloadQuality ?? this.downloadQuality,
      notifyStaleDownloads: notifyStaleDownloads ?? this.notifyStaleDownloads,
      importWithoutReview: importWithoutReview ?? this.importWithoutReview,
      theme: theme ?? this.theme,
      rain: rain ?? this.rain,
      reduceMotion: reduceMotion ?? this.reduceMotion,
      batterySaver: batterySaver ?? this.batterySaver,
      coverStyle: coverStyle ?? this.coverStyle,
      temporaryStreamQuality: clearTemporary
          ? null
          : (temporaryStreamQuality ?? this.temporaryStreamQuality),
      streamQualityChangeKind: clearStreamQualityChangeKind
          ? null
          : (streamQualityChangeKind ?? this.streamQualityChangeKind),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AppSettings &&
      other.persistedStreamQuality == persistedStreamQuality &&
      other.temporaryStreamQuality == temporaryStreamQuality &&
      other.downloadQuality == downloadQuality &&
      other.notifyStaleDownloads == notifyStaleDownloads &&
      other.importWithoutReview == importWithoutReview &&
      other.theme == theme &&
      other.rain == rain &&
      other.reduceMotion == reduceMotion &&
      other.batterySaver == batterySaver &&
      other.coverStyle == coverStyle &&
      other.streamQualityChangeKind == streamQualityChangeKind;

  @override
  int get hashCode => Object.hash(
    persistedStreamQuality,
    temporaryStreamQuality,
    downloadQuality,
    notifyStaleDownloads,
    importWithoutReview,
    theme,
    rain,
    reduceMotion,
    batterySaver,
    coverStyle,
    streamQualityChangeKind,
  );
}

class SettingsNotifier extends AsyncNotifier<AppSettings> {
  static const _streamQualityKey = 'settings.streamQuality';
  static const _downloadQualityKey = 'settings.downloadQuality';
  static const _notifyStaleDownloadsKey = 'settings.notifyStaleDownloads';
  static const _importWithoutReviewKey = 'uploads.import_without_review';
  static const _themeKey = 'settings.theme';
  static const _rainKey = 'settings.rain';
  static const _reduceMotionKey = 'settings.reduceMotion';
  static const _batterySaverKey = 'settings.batterySaver';
  static const _coverStyleKey = 'settings.coverStyle';
  static const _defaultQuality = originalQuality;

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
        current.copyWith(
          persistedStreamQuality: reconciled.persistedStreamQuality,
          clearStreamQualityChangeKind: true,
        ),
      );
    } finally {
      if (!_syncDone.isCompleted) _syncDone.complete();
    }
  }

  AppSettings _read(SharedPreferences prefs) {
    final stream = prefs.getString(_streamQualityKey);
    final download = prefs.getString(_downloadQualityKey);
    return AppSettings(
      persistedStreamQuality: isValidQuality(stream)
          ? stream!
          : _defaultQuality,
      downloadQuality: isValidQuality(download) ? download! : _defaultQuality,
      notifyStaleDownloads: prefs.getBool(_notifyStaleDownloadsKey) ?? true,
      importWithoutReview: prefs.getBool(_importWithoutReviewKey) ?? false,
      theme: _enumByName(
        AppThemeChoice.values,
        prefs.getString(_themeKey),
        AppThemeChoice.dark,
      ),
      rain: prefs.getBool(_rainKey) ?? true,
      reduceMotion: prefs.getBool(_reduceMotionKey) ?? false,
      batterySaver: prefs.getBool(_batterySaverKey) ?? false,
      coverStyle: _enumByName(
        CoverStyle.values,
        prefs.getString(_coverStyleKey),
        CoverStyle.mutedColors,
      ),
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
      return local.copyWith(persistedStreamQuality: quality);
    } catch (e) {
      developer.log(
        'Could not sync quality from backend: $e',
        name: 'SettingsNotifier',
      );
      return local;
    }
  }

  /// Current settings, or the default fallback when state hasn't loaded yet.
  AppSettings get _current =>
      state.value ??
      const AppSettings(
        persistedStreamQuality: _defaultQuality,
        downloadQuality: _defaultQuality,
      );

  /// Sends [quality] to the backend so the server warms all tracks at the new
  /// default. On success, persists to SharedPreferences and updates state.
  /// On PUT failure, leaves state and prefs unchanged (the old default stays
  /// the default) and rethrows: a refused default is not shown as the
  /// default.
  Future<void> setStreamQualityFull(String quality) async {
    if (!isValidQuality(quality)) {
      throw ArgumentError('invalid stream quality: $quality');
    }

    // PUT first; only persist on success. A failed PUT must not leave prefs
    // ahead of the backend — that breaks cross-device sync.
    // A reset or a log-out during the PUT must win over its late answer (as
    // the reconcile does).
    final generation = ref.read(localResetServiceProvider).generation;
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

    if (!ref.mounted ||
        ref.read(localResetServiceProvider).generation != generation) {
      return;
    }
    final prefs = await ref.read(sharedPreferencesProvider.future);
    await prefs.setString(_streamQualityKey, quality);

    state = AsyncData(
      _current.copyWith(
        persistedStreamQuality: quality,
        streamQualityChangeKind: QualityChangeKind.full,
        clearTemporary: true,
      ),
    );
  }

  /// Sets [quality] for this session only — not persisted to prefs and reverts
  /// on app restart. Only rebuilds the current playlist source (cheap).
  void setStreamQualityTemporary(String quality) {
    if (!isValidQuality(quality)) {
      throw ArgumentError('invalid stream quality: $quality');
    }
    state = AsyncData(
      _current.copyWith(
        temporaryStreamQuality: quality,
        streamQualityChangeKind: QualityChangeKind.temporary,
      ),
    );
  }

  Future<void> setDownloadQuality(String quality) async {
    if (!isValidQuality(quality)) {
      throw ArgumentError('invalid download quality: $quality');
    }
    final prefs = await ref.read(sharedPreferencesProvider.future);
    await prefs.setString(_downloadQualityKey, quality);
    state = AsyncData(_current.copyWith(downloadQuality: quality));
  }

  /// Pure-prefs mutator (no backend reconcile), mirroring [setDownloadQuality].
  Future<void> setNotifyStaleDownloads(bool notify) async {
    final prefs = await ref.read(sharedPreferencesProvider.future);
    await prefs.setBool(_notifyStaleDownloadsKey, notify);
    state = AsyncData(_current.copyWith(notifyStaleDownloads: notify));
  }

  /// Pure-prefs mutator (no backend reconcile), mirroring
  /// [setNotifyStaleDownloads]. Kept as last set.
  Future<void> setImportWithoutReview(bool value) async {
    final prefs = await ref.read(sharedPreferencesProvider.future);
    await prefs.setBool(_importWithoutReviewKey, value);
    state = AsyncData(_current.copyWith(importWithoutReview: value));
  }

  // The look and effects settings are stored on this device only, under
  // `settings.<field name>`; the two enums as their value's `name`.

  Future<void> setTheme(AppThemeChoice theme) async {
    final prefs = await ref.read(sharedPreferencesProvider.future);
    await prefs.setString(_themeKey, theme.name);
    state = AsyncData(_current.copyWith(theme: theme));
  }

  Future<void> setRain(bool value) async {
    final prefs = await ref.read(sharedPreferencesProvider.future);
    await prefs.setBool(_rainKey, value);
    state = AsyncData(_current.copyWith(rain: value));
  }

  Future<void> setReduceMotion(bool value) async {
    final prefs = await ref.read(sharedPreferencesProvider.future);
    await prefs.setBool(_reduceMotionKey, value);
    state = AsyncData(_current.copyWith(reduceMotion: value));
  }

  Future<void> setBatterySaver(bool value) async {
    final prefs = await ref.read(sharedPreferencesProvider.future);
    await prefs.setBool(_batterySaverKey, value);
    state = AsyncData(_current.copyWith(batterySaver: value));
  }

  Future<void> setCoverStyle(CoverStyle style) async {
    final prefs = await ref.read(sharedPreferencesProvider.future);
    await prefs.setString(_coverStyleKey, style.name);
    state = AsyncData(_current.copyWith(coverStyle: style));
  }
}

/// The value whose `name` is [stored], or [fallback] when it is absent or not
/// one of [values].
T _enumByName<T extends Enum>(List<T> values, String? stored, T fallback) {
  for (final value in values) {
    if (value.name == stored) return value;
  }
  return fallback;
}

final settingsProvider = AsyncNotifierProvider<SettingsNotifier, AppSettings>(
  SettingsNotifier.new,
);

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

final downloadQualityProvider = Provider<String>((ref) {
  final settings = ref.watch(settingsProvider).value;
  return settings?.downloadQuality ?? originalQuality;
});

/// Which Home sections the user hid, stored on this device. Holds
/// [HomeSectionSpec.hidePreferenceKey] values; a key not in [hidden] shows.
class HomeLayoutPreferences {
  const HomeLayoutPreferences({this.hidden = const {}});

  final Set<String> hidden;

  bool isHidden(String key) => hidden.contains(key);

  @override
  bool operator ==(Object other) =>
      other is HomeLayoutPreferences &&
      other.hidden.length == hidden.length &&
      other.hidden.containsAll(hidden);

  @override
  int get hashCode => Object.hashAllUnordered(hidden);
}

/// [HomeLayoutPreferences] over `SharedPreferences` only (no backend, unlike
/// [SettingsNotifier]).
class HomeLayoutPreferencesNotifier
    extends AsyncNotifier<HomeLayoutPreferences> {
  static const _hiddenKey = 'settings.homeHiddenSections';

  @override
  Future<HomeLayoutPreferences> build() async {
    final prefs = await ref.read(sharedPreferencesProvider.future);
    return HomeLayoutPreferences(
      hidden: (prefs.getStringList(_hiddenKey) ?? const <String>[]).toSet(),
    );
  }

  /// Calls run one after another, so two toggles inside one platform write
  /// both stick.
  Future<void> _queue = Future.value();

  Future<void> setHidden(String key, bool hidden) {
    final run = _queue.then((_) => _setHidden(key, hidden));
    _queue = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<void> _setHidden(String key, bool hidden) async {
    final current = (await future).hidden;
    if (current.contains(key) == hidden) return;
    final next = {...current};
    hidden ? next.add(key) : next.remove(key);
    final prefs = await ref.read(sharedPreferencesProvider.future);
    // A refused write must not look saved: the toggle reports it.
    if (!await prefs.setStringList(_hiddenKey, next.toList()..sort())) {
      throw StateError('the Home layout could not be saved');
    }
    state = AsyncData(HomeLayoutPreferences(hidden: next));
  }
}

final homeLayoutPreferencesProvider =
    AsyncNotifierProvider<HomeLayoutPreferencesNotifier, HomeLayoutPreferences>(
      HomeLayoutPreferencesNotifier.new,
    );
