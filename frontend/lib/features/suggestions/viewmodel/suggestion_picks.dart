import 'dart:async';

import 'package:collection/collection.dart';
import 'package:frontend/models/browse_filters.dart';
import 'package:frontend/models/suggestions.dart' show SuggestionRail;
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/failure_log.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/home_suggestions_service.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:riverpod/riverpod.dart';

/// The picks of one rail.
class RailInPlay {
  /// Those shown, live; null until the first ones are read, and again after a
  /// change of the filter.
  List<TrackUI>? get tracks => _tracks;
  List<TrackUI>? _tracks;

  /// Whether there are no [tracks] for no other reason than the filter.
  bool get isEmptiedByFilter => _isEmptiedByFilter;
  bool _isEmptiedByFilter = false;

  /// Whether the last read of picks failed.
  bool get hasFailed => _hasFailed;
  bool _hasFailed = false;

  /// What the picks are from, without the tracks that were replaced.
  SuggestionSnapshot? _snapshot;

  /// The filter that [_tracks] are for.
  bool _isDownloadedOnly = false;

  /// The uuids of the rows that wait for a replacement.
  final _leaving = <String>{};
  bool _isReplacing = false;

  /// The track that the user started in this rail, until another one plays.
  String? _tapped;
  bool _isStarting = false;
}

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

  final _rails = <SuggestionRail, RailInPlay>{};

  /// The rails whose picks are to be read next.
  final _wanted = <SuggestionRail>{};
  bool _isReading = false;

  bool _isDownloadedOnly = false;
  bool _isHomeVisible = true;
  bool _isPaused = false;
  bool _isDisposed = false;

  Set<String> _watched = const {};
  StreamSubscription<List<TrackUI>>? _watch;

  bool get isDownloadedOnly => _isDownloadedOnly;

  /// Null while [rail] is not to be shown.
  RailInPlay? operator [](SuggestionRail rail) => _rails[rail];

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
      _rails[rail] = RailInPlay();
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
    for (final rail in _rails.values) {
      rail._leaving.clear();
    }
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
      if (rail._isDownloadedOnly == _isDownloadedOnly) continue;
      rail
        .._isDownloadedOnly = _isDownloadedOnly
        .._tracks = null
        .._leaving.clear();
    }
    _read(_rails.keys);
    _changed();
  }

  /// Takes new picks for the rails whose last read failed.
  void retry() {
    _read([
      for (final MapEntry(key: rail, value: picks) in _rails.entries)
        if (picks.hasFailed) rail,
    ]);
    _changed();
  }

  /// Runs [start], by which the user starts the track [uuid] of [rail]: its row
  /// stays when it becomes the current one.
  Future<PlaybackOutcome> startFrom(
    SuggestionRail rail,
    String uuid,
    Future<PlaybackOutcome> Function() start,
  ) async {
    final picks = _rails[rail]
      ?.._tapped = uuid
      .._isStarting = true;
    var isAccepted = false;
    try {
      final outcome = await start();
      isAccepted = outcome is Accepted;
      return outcome;
    } finally {
      picks?._isStarting = false;
      if (!isAccepted) picks?._tapped = null;
    }
  }

  /// The track [uuid] has become the current one.
  void onStarted(String uuid) {
    for (final rail in _rails.values) {
      if (rail._tapped == uuid) continue;
      if (!rail._isStarting) rail._tapped = null;
      _replace(rail, {uuid});
    }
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
      _rails[rail]!._hasFailed = false;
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
        final view = await _resolve(snapshot);
        for (final rail in asked.keys.where(isStillAsked)) {
          _show(_rails[rail]!, snapshot, view.of(rail));
        }
      } catch (error, stack) {
        _logFailure(error, stack);
        for (final rail in asked.keys.where(isStillAsked)) {
          _rails[rail]!._hasFailed = true;
        }
      }
      _changed();
    }
    _isReading = false;
  }

  /// The picks from [snapshot] without the track that is the current one at
  /// their end. Nothing may be awaited between this and showing them.
  Future<SuggestionView> _resolve(SuggestionSnapshot snapshot) async {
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
      if (_isDisposed || current == _currentUuid()) return view;
    }
  }

  void _show(RailInPlay rail, SuggestionSnapshot snapshot, RailPicks picks) {
    rail
      .._snapshot = snapshot
      .._tracks = picks.tracks
      .._isEmptiedByFilter = picks.emptiedByFilter
      .._leaving.clear();
  }

  /// Puts other picks in the rows of [uuids], or takes the rows out when there
  /// are no more.
  void _replace(RailInPlay rail, Set<String> uuids) {
    final shown = {
      for (final track in rail._tracks ?? <TrackUI>[]) track.uuidId,
    }..removeAll(rail._leaving);
    final leaving = shown.intersection(uuids);
    if (!_isHomeVisible || leaving.isEmpty) return;
    rail
      .._leaving.addAll(leaving)
      .._snapshot = rail._snapshot!.without(leaving);
    if (!rail._isReplacing) unawaited(_replaceLeaving(rail));
  }

  Future<void> _replaceLeaving(RailInPlay rail) async {
    rail._isReplacing = true;
    while (rail._leaving.isNotEmpty && !_isDisposed) {
      final snapshot = rail._snapshot!;
      SuggestionView? view;
      try {
        view = await _resolve(snapshot);
      } catch (error, stack) {
        _logFailure(error, stack);
      }
      // Other rows leave too by now, or there are new picks.
      if (!identical(snapshot, rail._snapshot)) continue;
      if (rail._leaving.isEmpty) break;
      _fillPlaces(rail, view);
      _changed();
    }
    rail._isReplacing = false;
  }

  void _fillPlaces(RailInPlay rail, SuggestionView? view) {
    final name = _rails.entries
        .where((entry) => identical(entry.value, rail))
        .firstOrNull
        ?.key;
    if (name == null) {
      rail._leaving.clear();
      return;
    }
    final before = rail._tracks!;
    final shown = {for (final track in before) track.uuidId};
    final picks = view?.of(name);
    final others = (picks?.tracks ?? const <TrackUI>[])
        .where((track) => !shown.contains(track.uuidId))
        .iterator;
    rail
      .._tracks = [
        for (final track in before)
          if (!rail._leaving.contains(track.uuidId))
            track
          else if (others.moveNext())
            others.current,
      ]
      .._isEmptiedByFilter = picks?.emptiedByFilter ?? false
      .._hasFailed = rail._hasFailed || picks == null
      .._leaving.clear();
  }

  /// Watches the shown tracks, but only while they can be seen.
  void _followLibrary() {
    final isSeen = _isHomeVisible && !_isPaused && !_isDisposed;
    final shown = {
      if (isSeen)
        for (final rail in _rails.values)
          for (final track in rail._tracks ?? <TrackUI>[]) track.uuidId,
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
      rail._tracks = rail._tracks
          ?.map((track) => now[track.uuidId] ?? track)
          .toList(growable: false);
      _replace(rail, gone);
    }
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
  ref
    ..onCancel(picks.pause)
    ..onResume(picks.resume)
    ..onDispose(picks.dispose)
    ..listen(
      settingsProvider,
      (_, settings) => picks.setShown(_shownRails(settings)),
    )
    ..listen(currentTrackProvider.select((track) => track?.uuidId), (_, uuid) {
      if (uuid != null) picks.onStarted(uuid);
    });
  return picks;
});

/// None until the settings are read.
Set<SuggestionRail> _shownRails(AsyncValue<AppSettings> settings) => {
  if (settings.hasValue || settings.hasError)
    for (final rail in SuggestionRail.values)
      if (settings.get(shownSettingOf(rail))) rail,
};
