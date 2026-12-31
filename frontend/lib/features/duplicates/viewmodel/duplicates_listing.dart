import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/duplicate_pair_status.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/duplicates/duplicates_decisions.dart';
import 'package:frontend/services/duplicates/duplicates_delete_rules.dart';
import 'package:frontend/services/duplicates/duplicates_review.dart';

/// The pages of one list, from the first one on, as far as they were read.
class DuplicatesListing {
  /// Before the first page. [decisions] are those of the moment when it is
  /// asked for.
  DuplicatesListing(this.status, Map<String, PairDecision> decisions)
    : _decisionsBefore = decisions,
      _pairs = const [],
      nextAfter = null,
      hasMore = true;

  DuplicatesListing._(
    this.status,
    this._decisionsBefore,
    this._pairs,
    this.nextAfter,
  ) : hasMore = nextAfter != null;

  final DuplicatePairStatus status;
  final Map<String, PairDecision> _decisionsBefore;
  final List<DuplicatePairDto> _pairs;

  /// Where the next page starts; null for the first one and after the last.
  final String? nextAfter;

  final bool hasMore;

  DuplicatesListing withPage(DuplicatePairPageDto page) => DuplicatesListing._(
    status,
    _decisionsBefore,
    [..._pairs, ...page.pairs],
    page.nextAfter,
  );

  /// The pairs to show, in the server's order: without those that have a track
  /// of [deletedTracks], and with the [decisions] that the server may not have
  /// known when it answered.
  List<DuplicatePairDto> shownWith(
    Map<String, PairDecision> decisions,
    Set<String> deletedTracks,
  ) {
    final news = {
      for (final MapEntry(:key, :value) in decisions.entries)
        if (value.isBeingSent || !identical(value, _decisionsBefore[key]))
          key: value,
    };
    final shown = {
      for (final decision in news.values)
        if (decision.shownOn == status && _reaches(decision.pair))
          decision.pair.key: decision.pair,
      for (final pair in _pairs)
        if (!news.containsKey(pair.key) || news[pair.key]!.shownOn == status)
          pair.key: pair,
    };
    return [
      for (final pair in shown.values)
        if (!deletedTracks.contains(pair.uuidA) &&
            !deletedTracks.contains(pair.uuidB))
          pair,
    ]..sort(compareDuplicatePairs);
  }

  /// Whether [pair] would be on one of the pages that were read.
  bool _reaches(DuplicatePairDto pair) =>
      !hasMore ||
      _pairs.isNotEmpty && compareDuplicatePairs(pair, _pairs.last) <= 0;
}

/// The copies as the library on this device has them, and the revisions of
/// them that a list was to be read again for.
class LibraryRevisions {
  final _held = <String, TrackUI>{};
  final _claimed = <(String, int)>{};

  void hear(Map<String, TrackUI?> copies) {
    for (final track in copies.values.nonNulls) {
      _held[track.uuidId] = track;
    }
  }

  /// Whether the list has to be read again because the library has a copy of
  /// [pair] newer than it is listed. True once for a revision.
  bool claimReread(DuplicatePairDto pair) {
    var isNews = false;
    for (final listed in [pair.trackA, pair.trackB]) {
      final held = _held[listed.uuidId];
      if (held == null || !held.isNewerThan(listed.revision)) continue;
      isNews |= _claimed.add((listed.uuidId, held.revision));
    }
    return isNews;
  }
}

/// The pair of a list that the user went to, and whether the one after it was
/// asked for and is not read yet.
class ChosenPair {
  DuplicatePairDto? _pair;

  bool _isNextAwaited = false;

  /// Null for the first one. It may have left the list.
  DuplicatePairDto? get pair => _pair;

  /// So that a list read again is searched for [shown], the pair on screen.
  void keep(DuplicatePairDto? shown) => _pair = shown ?? _pair;

  void choose(DuplicatePairDto? chosen) {
    _pair = chosen;
    _isNextAwaited = false;
  }

  void awaitNextAfter(DuplicatePairDto chosen) {
    _pair = chosen;
    _isNextAwaited = true;
  }

  /// Goes to the pair that was awaited, if [shown] now has it.
  void takeListing(List<DuplicatePairDto> shown) {
    if (!_isNextAwaited) return;
    _isNextAwaited = false;
    final place = _placeIn(shown, skipsChosen: true);
    if (place != null) _pair = shown[place];
  }

  bool isThereToShow(List<DuplicatePairDto> shown) =>
      _placeIn(shown, skipsChosen: _isNextAwaited) != null;

  /// The place in [shown] of the pair on screen; null when there is none. The
  /// last one stands in where none comes after [pair], unless more are on the
  /// way.
  int? placeOnScreen(
    List<DuplicatePairDto> shown, {
    required bool isMoreAwaited,
  }) {
    final place = _placeIn(shown);
    if (place != null || shown.isEmpty || isMoreAwaited) return place;
    return shown.length - 1;
  }

  /// The place of [pair], or of the one after it where it is not in [shown] or
  /// [skipsChosen].
  int? _placeIn(List<DuplicatePairDto> shown, {bool skipsChosen = false}) {
    var place = 0;
    if (pair case final chosen?) {
      place = shown.indexWhere((it) => it.key == chosen.key);
      if (place >= 0) {
        if (skipsChosen) place++;
      } else {
        place = shown.indexWhere((it) => compareDuplicatePairs(it, chosen) > 0);
      }
    }
    return place >= 0 && place < shown.length ? place : null;
  }
}
