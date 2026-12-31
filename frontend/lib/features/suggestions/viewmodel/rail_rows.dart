import 'package:collection/collection.dart';
import 'package:frontend/models/suggestions.dart' show SuggestionRail;
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/repositories/home_suggestions_service.dart';

/// The tracks of one rail, and which of them wait for another in their place.
class RailRows {
  RailRows(this.rail, {required bool isDownloadedOnly})
    : _isDownloadedOnly = isDownloadedOnly;

  final SuggestionRail rail;

  /// Null until the first ones are read, and again after a change of the
  /// filter.
  List<TrackUI>? get tracks => _tracks;
  List<TrackUI>? _tracks;

  /// The filter that [tracks] are for.
  bool _isDownloadedOnly;

  /// Whether there are no [tracks] for no other reason than the filter.
  bool get isEmptiedByFilter => _isEmptiedByFilter;
  bool _isEmptiedByFilter = false;

  /// Goes up when new picks are other tracks than those here, or in another
  /// order, not when single rows are replaced.
  int get pickRound => _pickRound;
  int _pickRound = 0;

  /// Whether the last read of picks failed.
  bool hasFailed = false;

  /// What [tracks] are from, without those that left. Another one after each
  /// change of what is to be shown.
  SuggestionSnapshot? get snapshot => _snapshot;
  SuggestionSnapshot? _snapshot;

  /// The uuids of the rows that wait for another track in their place.
  final _leaving = <String>{};

  bool get waitsForOthers => _leaving.isNotEmpty;

  /// The track that the user started in this rail, until another one plays.
  String? _tapped;
  bool _isStarting = false;

  /// The rows go when they are for another filter than [isDownloadedOnly].
  void useFilter({required bool isDownloadedOnly}) {
    if (isDownloadedOnly == _isDownloadedOnly) return;
    _isDownloadedOnly = isDownloadedOnly;
    _tracks = null;
    _leaving.clear();
  }

  /// Shows the picks of [view], which are from [snapshot] without the track
  /// that is the current one.
  void show(
    SuggestionSnapshot snapshot,
    SuggestionView view, {
    required String? currentUuid,
  }) {
    final picks = view.of(rail);
    _snapshot = currentUuid == null
        ? snapshot
        : snapshot.without({currentUuid});
    hasFailed = false;
    if (!const ListEquality<String>().equals(
      _uuidsOf(_tracks),
      _uuidsOf(picks.tracks),
    )) {
      _pickRound++;
    }
    _tracks = picks.tracks;
    _isEmptiedByFilter = picks.emptiedByFilter;
    _leaving.clear();
  }

  static List<String>? _uuidsOf(List<TrackUI>? tracks) =>
      tracks?.map((track) => track.uuidId).toList();

  /// Has the rows of [uuids] wait for other tracks, and [snapshot] never
  /// suggest theirs again.
  void leave(Set<String> uuids) {
    final leaving = {
      for (final track in tracks ?? <TrackUI>[])
        if (uuids.contains(track.uuidId)) track.uuidId,
    }..removeAll(_leaving);
    if (leaving.isEmpty) return;
    _leaving.addAll(leaving);
    _snapshot = _snapshot!.without(leaving);
  }

  /// The rows that wait for others stay as they are.
  void keepAll() => _leaving.clear();

  /// Puts picks of [view] that are not shown yet in the rows that wait, and
  /// takes out the rows that get none. [view] is null when it could not be
  /// read.
  void fillPlaces(SuggestionView? view) {
    final picks = view?.of(rail);
    final before = _tracks!;
    final shown = {for (final track in before) track.uuidId};
    final others = (picks?.tracks ?? const <TrackUI>[])
        .where((track) => !shown.contains(track.uuidId))
        .iterator;
    _tracks = [
      for (final track in before)
        if (!_leaving.contains(track.uuidId))
          track
        else if (others.moveNext())
          others.current,
    ];
    _isEmptiedByFilter = picks?.emptiedByFilter ?? false;
    if (picks == null) hasFailed = true;
    _leaving.clear();
  }

  /// Shows the tracks as the library holds them [now], by their uuid.
  void follow(Map<String, TrackUI> now) => _tracks = _tracks
      ?.map((track) => now[track.uuidId] ?? track)
      .toList(growable: false);

  /// Runs [start], by which the user starts the track [uuid] of this rail: its
  /// row stays when it becomes the current one.
  Future<PlaybackOutcome> startFrom(
    String uuid,
    Future<PlaybackOutcome> Function() start,
  ) async {
    _tapped = uuid;
    _isStarting = true;
    var isAccepted = false;
    try {
      final outcome = await start();
      isAccepted = outcome is Accepted;
      return outcome;
    } finally {
      _isStarting = false;
      if (!isAccepted) _tapped = null;
    }
  }

  /// The track [uuid] has become the current one. It is not suggested again
  /// from [snapshot], and its row leaves, unless the user started it there.
  void onStarted(String uuid) {
    if (_tapped == uuid) return;
    if (!_isStarting) _tapped = null;
    leave({uuid});
    if (!_leaving.contains(uuid)) _snapshot = _snapshot?.without({uuid});
  }
}
