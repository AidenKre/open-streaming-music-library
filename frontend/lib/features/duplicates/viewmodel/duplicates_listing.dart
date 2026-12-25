import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/duplicate_pair_status.dart';
import 'package:frontend/services/duplicates/duplicates_decisions.dart';
import 'package:frontend/services/duplicates/duplicates_delete_rules.dart';
import 'package:frontend/services/duplicates/duplicates_review.dart';

extension PairKey on DuplicatePairDto {
  String get key => pairKey(uuidA, uuidB);
}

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

/// The place in [shown] of the pair [at], or without it of the one after it;
/// null when there is none. With [isPast] always of the one after it.
int? placeFrom(
  List<DuplicatePairDto> shown,
  DuplicatePairDto? at, {
  bool isPast = false,
}) {
  var place = 0;
  if (at != null) {
    place = shown.indexWhere((pair) => pair.key == at.key);
    if (place >= 0) {
      if (isPast) place++;
    } else {
      place = shown.indexWhere((pair) => compareDuplicatePairs(pair, at) > 0);
    }
  }
  return place >= 0 && place < shown.length ? place : null;
}
