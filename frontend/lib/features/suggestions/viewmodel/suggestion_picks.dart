import 'dart:async';

import 'package:collection/collection.dart';
import 'package:frontend/features/suggestions/viewmodel/rail_rows.dart';
import 'package:frontend/models/browse_filters.dart';
import 'package:frontend/models/suggestions.dart' show SuggestionRail;
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/failure_log.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/home_suggestions_service.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:riverpod/riverpod.dart';

/// The picks of the rails that are shown, and when they change: all together
/// with a new snapshot, or one row at a time when its track starts elsewhere or
/// leaves the library.
class SuggestionPicks {
  /// Takes the first picks of the rails [shown]. [onChange] hears of every
  /// later change.
  SuggestionPicks({
    required HomeSuggestionsService service,
    required BrowseRepository library,
    required String? Function() currentUuid,
    required FailureLog log,
    required Set<SuggestionRail> shown,
    required void Function() onChange,
  }) : _service = service,
       _library = library,
       _currentUuid = currentUuid,
       _log = log,
       _onChange = onChange {
    _addRails(shown);
  }

  final HomeSuggestionsService _service;
  final BrowseRepository _library;
  final String? Function() _currentUuid;
  final FailureLog _log;
  final void Function() _onChange;

  final _rails = <SuggestionRail, RailRows>{};

  /// The rails whose picks are to be read next.
  final _wanted = <SuggestionRail>{};
  bool _isReading = false;

  /// The rails for which other tracks are being read.
  final _replacing = <RailRows>{};

  bool _isDownloadedOnly = false;
  bool _isHomeVisible = true;
  bool _isPaused = false;
  bool _isDisposed = false;

  Set<String> _watched = const {};
  StreamSubscription<List<TrackUI>>? _watch;

  bool get isDownloadedOnly => _isDownloadedOnly;

  /// Null while [rail] is not to be shown.
  RailRows? operator [](SuggestionRail rail) => _rails[rail];

  void setShown(Set<SuggestionRail> shown) {
    final before = _rails.keys.toSet();
    if (const SetEquality<SuggestionRail>().equals(before, shown)) return;
    _rails.removeWhere((rail, _) => !shown.contains(rail));
    _wanted.removeWhere((rail) => !shown.contains(rail));
    _addRails(shown.difference(before));
    _changed();
  }

  void _addRails(Set<SuggestionRail> added) {
    for (final rail in added) {
      _rails[rail] = RailRows(rail, isDownloadedOnly: _isDownloadedOnly);
    }
    _read(added);
  }

  void setHomeVisible(bool visible) {
    if (visible == _isHomeVisible) return;
    _isHomeVisible = visible;
    if (visible) {
      takeNewPicks();
      return;
    }
    _wanted.clear();
    _keepAll();
    _followLibrary();
  }

  void setDownloadedOnly(bool value) {
    if (value == _isDownloadedOnly) return;
    _isDownloadedOnly = value;
    takeNewPicks();
  }

  /// Takes new picks for every rail. The old ones stay until then, unless they
  /// are for another filter.
  void takeNewPicks() {
    if (!_isHomeVisible) return;
    for (final rail in _rails.values) {
      rail.useFilter(isDownloadedOnly: _isDownloadedOnly);
    }
    _read(_rails.keys);
    _changed();
  }

  /// Takes new picks for the rails whose last read failed.
  void retry() {
    _read([
      for (final rows in _rails.values)
        if (rows.hasFailed) rows.rail,
    ]);
    _changed();
  }

  /// The track [uuid] has become the current one.
  void onStarted(String uuid) {
    for (final rail in _rails.values) {
      rail.onStarted(uuid);
    }
    _replaceLeaving();
  }

  void pause() {
    _isPaused = true;
    _followLibrary();
  }

  void resume() {
    _isPaused = false;
    _followLibrary();
  }

  void dispose() {
    _isDisposed = true;
    _followLibrary();
  }

  void _changed() {
    if (_isDisposed) return;
    _followLibrary();
    _onChange();
  }

  /// Reads new picks for [rails] with one snapshot. While a read is out they
  /// wait for its end, and what it brings for them is dropped.
  void _read(Iterable<SuggestionRail> rails) {
    if (!_isHomeVisible) return;
    for (final rail in rails) {
      _wanted.add(rail);
      _rails[rail]!.hasFailed = false;
    }
    if (!_isReading) unawaited(_readWanted());
  }

  Future<void> _readWanted() async {
    _isReading = true;
    while (true) {
      // What is asked for at one moment is read once.
      await null;
      if (_wanted.isEmpty || _isDisposed) break;
      final asked = {for (final rail in _wanted) rail: _rails[rail]!};
      _wanted.clear();
      bool isStillAsked(SuggestionRail rail) =>
          _isHomeVisible &&
          identical(_rails[rail], asked[rail]) &&
          !_wanted.contains(rail);
      try {
        final snapshot = await _service.capture();
        await _resolve(snapshot, (view) {
          for (final rail in asked.keys.where(isStillAsked)) {
            _rails[rail]!.show(snapshot, view, currentUuid: _currentUuid());
          }
        });
      } catch (error, stack) {
        _logFailure(error, stack);
        for (final rail in asked.keys.where(isStillAsked)) {
          _rails[rail]!.hasFailed = true;
        }
      }
      _changed();
    }
    _isReading = false;
  }

  /// Hands [use] the picks from [snapshot] without the track that is the
  /// current one at that moment.
  Future<void> _resolve(
    SuggestionSnapshot snapshot,
    void Function(SuggestionView view) use,
  ) async {
    while (true) {
      final current = _currentUuid();
      final view = await _service.resolve(
        snapshot,
        currentUuid: current,
        filter: BrowseFilters(
          downloaded: _isDownloadedOnly,
          policy: OfflineFilterPolicy.manual,
        ),
      );
      if (_isDisposed || current == _currentUuid()) return use(view);
    }
  }

  void _replaceLeaving() {
    if (!_isHomeVisible) return _keepAll();
    for (final rail in _rails.values) {
      if (rail.waitsForOthers && _replacing.add(rail)) {
        unawaited(_replaceIn(rail));
      }
    }
  }

  void _keepAll() {
    for (final rail in _rails.values) {
      rail.keepAll();
    }
  }

  Future<void> _replaceIn(RailRows rail) async {
    while (rail.waitsForOthers && !_isDisposed) {
      final snapshot = rail.snapshot!;
      void fillPlaces(SuggestionView? view) {
        // Other rows leave too by now, or there are new picks.
        if (!identical(snapshot, rail.snapshot) || !rail.waitsForOthers) return;
        rail.fillPlaces(view);
        _changed();
      }

      try {
        await _resolve(snapshot, fillPlaces);
      } catch (error, stack) {
        _logFailure(error, stack);
        fillPlaces(null);
      }
    }
    _replacing.remove(rail);
  }

  /// Watches the shown tracks, but only while they can be seen.
  void _followLibrary() {
    final isSeen = _isHomeVisible && !_isPaused && !_isDisposed;
    final shown = {
      if (isSeen)
        for (final rail in _rails.values)
          for (final track in rail.tracks ?? <TrackUI>[]) track.uuidId,
    };
    if (const SetEquality<String>().equals(shown, _watched)) return;
    unawaited(_watch?.cancel());
    _watched = shown;
    _watch = shown.isEmpty
        ? null
        : _library
              .watchTracksByUuids([...shown])
              .listen(
                (tracks) => _onLibrary(shown, tracks),
                onError: _logFailure,
              );
  }

  /// The library holds [tracks] now of those with the uuids [asked].
  void _onLibrary(Set<String> asked, List<TrackUI> tracks) {
    final now = {for (final track in tracks) track.uuidId: track};
    final gone = asked.difference(now.keys.toSet());
    for (final rail in _rails.values) {
      rail
        ..follow(now)
        ..leave(gone);
    }
    _replaceLeaving();
    _changed();
  }

  void _logFailure(Object error, StackTrace stack) {
    if (_isDisposed) return;
    _log(
      'Suggestions could not be read',
      name: 'SuggestionPicks',
      error: error,
      stackTrace: stack,
    );
  }
}

/// The picks of Home's rails. It tells its listeners each time they change, and
/// is never built again, so that no picks are lost by that.
final suggestionPicksProvider = Provider.autoDispose<SuggestionPicks>((ref) {
  final picks = SuggestionPicks(
    service: ref.read(homeSuggestionsServiceProvider),
    library: ref.read(browseRepositoryProvider),
    currentUuid: () =>
        ref.mounted ? ref.read(currentTrackProvider)?.uuidId : null,
    log: ref.read(failureLogProvider),
    shown: _shownRails(ref.read(settingsProvider)),
    onChange: ref.notifyListeners,
  );
  // A listener of [ref] rests while the rails are not drawn, and would miss a
  // track that starts and ends meanwhile.
  final starts = ref.container.listen(
    currentTrackProvider.select((track) => track?.uuidId),
    (_, uuid) {
      if (uuid != null) picks.onStarted(uuid);
    },
  );
  ref
    ..onCancel(picks.pause)
    ..onResume(picks.resume)
    ..onDispose(starts.close)
    ..onDispose(picks.dispose)
    ..listen(
      settingsProvider,
      (_, settings) => picks.setShown(_shownRails(settings)),
    );
  return picks;
});

/// None until the settings are read.
Set<SuggestionRail> _shownRails(AsyncValue<AppSettings> settings) => {
  if (settings.hasValue || settings.hasError)
    for (final rail in SuggestionRail.values)
      if (settings.get(shownSettingOf(rail))) rail,
};
