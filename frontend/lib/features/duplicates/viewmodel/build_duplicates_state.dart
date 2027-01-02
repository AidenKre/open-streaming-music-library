import 'dart:math' show max;

import 'package:frontend/api/gated_send.dart';
import 'package:frontend/features/duplicates/viewmodel/duplicates_listing.dart';
import 'package:frontend/features/duplicates/viewmodel/duplicates_reading.dart';
import 'package:frontend/features/duplicates/viewmodel/duplicates_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app_info.dart' show isLosslessCodec;
import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/duplicate_pair_status.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/services/duplicates/duplicates_decisions.dart';
import 'package:frontend/services/duplicates/duplicates_delete_rules.dart';
import 'package:frontend/services/duplicates/duplicates_header.dart';
import 'package:frontend/services/duplicates/duplicates_review.dart';
import 'package:frontend/services/library_tools_pages.dart';

/// The last summary that was read, null until there is one, with the decisions
/// of that moment; and why the last read of it failed.
typedef SummaryReading = ({
  DuplicateSummaryDto? summary,
  Map<String, PairDecision> decisions,
  Object? error,
});

/// The list as it is to be shown. [listing] is null until its first page was
/// read, and [place] is that of the pair on screen in [shown].
typedef ListReading = ({
  DuplicatePairStatus filter,
  DuplicatesListing? listing,
  List<DuplicatePairDto> shown,
  int? place,
  bool isReading,
  bool isReadingAgain,
  Object? error,
});

DuplicatesState buildDuplicatesState(
  DuplicatesReading reading,
  SummaryReading summary,
  ListReading list, {
  required bool areDeletionsKnown,
}) {
  final (
    :filter,
    :listing,
    :shown,
    :place,
    :isReading,
    :isReadingAgain,
    :error,
  ) = list;
  final status = _statusOf(reading, list);
  final hasMore = listing?.hasMore ?? false;
  return DuplicatesState(
    syncLine: reading.syncLine,
    summaryStatus: _summaryStatus(reading, summary),
    header: switch (summary.summary) {
      null => null,
      final known => duplicatesHeader(known),
    },
    filter: filter,
    openCount: _countOn(DuplicatePairStatus.open, reading, summary),
    dismissedCount: _countOn(DuplicatePairStatus.dismissed, reading, summary),
    status: status,
    pair: place == null ? null : _pairOf(shown[place], reading.times),
    position: place == null ? null : place + 1,
    canGoPrevious: place != null && place > 0,
    canGoNext:
        place != null &&
        (place + 1 < shown.length ||
            hasMore && !isReading && !reading.isOffline),
    moreStatus: switch (error) {
      _ when status is ErrorStatus => const ReadyStatus(),
      null =>
        place != null && isReading && !isReadingAgain
            ? const LoadingStatus()
            : const ReadyStatus(),
      final error => _failed(
        reading,
        error,
        isReadingAgain
            ? duplicatesLoadFailedMessage
            : duplicatesPageFailedMessage,
      ),
    },
    isOffline: reading.isOffline,
    areDeletionsKnown: areDeletionsKnown,
  );
}

LoadStatus _statusOf(DuplicatesReading reading, ListReading list) {
  if (list.place != null) return const ReadyStatus();
  if (list.listing case final listing? when !listing.hasMore) {
    return EmptyStatus(
      message: switch (list.filter) {
        DuplicatePairStatus.open => 'No pairs to review',
        DuplicatePairStatus.dismissed => 'No dismissed pairs',
      },
    );
  }
  return _unread(
    reading,
    list.error,
    isReading: list.isReading,
    failure: duplicatesLoadFailedMessage,
  );
}

LoadStatus _summaryStatus(DuplicatesReading reading, SummaryReading summary) =>
    summary.summary != null
    ? const ReadyStatus()
    : _unread(
        reading,
        summary.error,
        isReading: false,
        failure: duplicatesSummaryFailedMessage,
      );

/// Of what is not there to be shown.
LoadStatus _unread(
  DuplicatesReading reading,
  Object? error, {
  required bool isReading,
  required String failure,
}) {
  if (error != null) return _failed(reading, error, failure);
  return reading.isOffline && !isReading
      ? _failed(reading, const BindingNotVerified(), failure)
      : const LoadingStatus();
}

ErrorStatus _failed(DuplicatesReading reading, Object error, String failure) =>
    ErrorStatus(
      message: error is BindingNotVerified
          ? duplicatesUnreachableText(
              libraryToolsUnreachable(
                blocked: reading.blocked,
                refusal: error.reason,
              ),
            )
          : failure,
      canRetry: !reading.isOffline && libraryToolsRetryHelps(reading.blocked),
    );

/// The number of pairs on the list [status]: that of the summary, with what was
/// decided since. Null when the summary does not know it.
int? _countOn(
  DuplicatePairStatus status,
  DuplicatesReading reading,
  SummaryReading summary,
) {
  final counted = switch (status) {
    DuplicatePairStatus.open => summary.summary?.openPairs,
    DuplicatePairStatus.dismissed => summary.summary?.dismissedPairs,
  };
  if (counted == null) return null;
  var count = counted;
  for (final MapEntry(:key, value: decision) in reading.decisions.entries) {
    final before = summary.decisions[key];
    final countedOn = before == null ? decision.first : before.confirmed;
    if (countedOn == status) count--;
    if (decision.shownOn == status) count++;
  }
  return max(0, count);
}

DuplicatePair _pairOf(DuplicatePairDto pair, DeviceTimeFormatter times) {
  final differing = differingFields(pair.trackA, pair.trackB, times: times);
  DuplicateCopy copyOf(DuplicatePairTrackDto track) => DuplicateCopy(
    id: track.uuidId,
    title: trackTitleOrUnknown(track.title),
    artist: track.artist ?? unknownArtistName,
    format: duplicateFieldText(track, DuplicateField.format, times: times),
    isLossless: isLosslessCodec(track.codec),
    bitrate: knownFieldText(track, DuplicateField.bitrate, times: times),
    sampleRate: knownFieldText(track, DuplicateField.sampleRate, times: times),
    added: duplicateFieldText(track, DuplicateField.addedDate, times: times),
    differences: [
      for (final field in [DuplicateField.duration, DuplicateField.album])
        if (differing.contains(field))
          DuplicateFact(
            label: duplicateFieldLabel(field),
            value: duplicateFieldText(track, field, times: times),
          ),
    ],
    fileProblem: copyFileStatusText(track),
  );
  return DuplicatePair(
    id: pair.key,
    badge: duplicateBadgeText(pair),
    a: copyOf(pair.trackA),
    b: copyOf(pair.trackB),
  );
}
