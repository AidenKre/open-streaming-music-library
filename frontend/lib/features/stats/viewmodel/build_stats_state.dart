import 'dart:math' show min;

import 'package:frontend/features/stats/viewmodel/stats_picker_page.dart';
import 'package:frontend/features/stats/viewmodel/stats_reading.dart';
import 'package:frontend/features/stats/viewmodel/stats_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/chart_scale.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/stats_period.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/services/history/history_diagnostics.dart';
import 'package:frontend/services/history/listening_sync_note.dart';
import 'package:intl/intl.dart';

/// What the user chose to see.
typedef StatsChoice = ({
  StatsFrame frame,

  /// Null for all time.
  LocalPeriodRange? period,

  /// Null while the picker is closed.
  StatsPickerPage? pickerPage,
});

/// Where the listener is.
typedef StatsPlace = ({ZoneOffsetAt offsetAt, int firstWeekday});

/// The state of the page from what the model says ([reading]). [hasFailed] is
/// whether the last snapshot could not be taken, [isBusy] whether a track is
/// being started.
StatsState buildStatsState(
  StatsReading reading,
  StatsChoice choice,
  StatsPlace place, {
  required bool hasFailed,
  required bool isBusy,
}) {
  final (:frame, :period, :pickerPage) = choice;
  final snapshot = reading.snapshot;
  return StatsState(
    status: switch (snapshot) {
      null when hasFailed => const ErrorStatus(
        message: statsLoadFailedMessage,
        canRetry: true,
      ),
      null => const LoadingStatus(),
      _ when !snapshot.hasHistory => EmptyStatus(
        message: reading.canHistoryBeMissing
            ? historyNotSyncedYetMessage
            : noListensMessage,
      ),
      _ => const ReadyStatus(),
    },
    syncLine: reading.syncLine,
    note: _noteOf(reading.diagnostics, snapshot?.pendingListens),
    frame: frame,
    period: period == null
        ? null
        : _periodOf(
            period,
            frame.periodOf(reading.today, firstWeekday: place.firstWeekday)!,
          ),
    numbers: snapshot == null
        ? null
        : _numbersOf(frame, snapshot.stats, reading.items, place),
    picker: period == null
        ? null
        : pickerPage?.draw(
            period: period,
            today: reading.today,
            firstWeekday: place.firstWeekday,
            listenDates: reading.listenDates,
          ),
    isOffline: reading.isOffline,
    isBusy: isBusy,
  );
}

StatsPeriod _periodOf(LocalPeriodRange period, LocalPeriodRange current) =>
    StatsPeriod(
      title: period.title,
      shortTitle: period.shortTitle,
      canGoNext: period.firstDate.isBefore(current.firstDate),
      canGoToCurrent: period != current,
    );

/// [pendingListens] is null while there is no snapshot.
String? _noteOf(HistoryDiagnostics? diagnostics, int? pendingListens) {
  final note = ListeningSyncNote.of(
    diagnostics: diagnostics,
    // Of a number that is not known nothing is said, as of none.
    pendingListens: pendingListens ?? 0,
  );
  if (note.syncFailed) {
    return [historyNotSyncedMessage, ?note.refusal].join(' ');
  }
  if (diagnostics?.frozenListens case final unsaved? when unsaved > 0) {
    return countText(
      unsaved,
      '1 listen could not be saved on this device yet.',
      'listens could not be saved on this device yet.',
    );
  }
  // Those of the snapshot can have been uploaded since.
  final waiting = diagnostics == null
      ? note.pendingListens
      : min(note.pendingListens, diagnostics.pending + diagnostics.quarantined);
  return waiting == 0
      ? null
      : countText(
          waiting,
          '1 listen from this device is not uploaded yet.',
          'listens from this device are not uploaded yet.',
        );
}

StatsNumbers _numbersOf(
  StatsFrame frame,
  ListeningStats stats,
  Map<ItemKind, List<StatsItem>> items,
  StatsPlace place,
) {
  final totals = stats.totals;
  final firstListen = totals.firstListenUtcMs;
  final times = DeviceTimeFormatter(offsetAt: place.offsetAt);
  return StatsNumbers(
    since: frame == StatsFrame.allTime && firstListen != null
        ? 'Since ${times.date(firstListen)}'
        : null,
    totals: [
      StatsTotal(
        'Listening time',
        formatListeningTotal(totals.listeningSeconds),
      ),
      StatsTotal('Plays', formatCount(totals.qualifiedPlays)),
      StatsTotal('Unique tracks', formatCount(totals.uniqueTracks)),
      if (stats.bucketUnit == StatsBucketUnit.hour)
        StatsTotal(
          'Active hours',
          formatCount(stats.buckets.where(_hasListens).length),
        )
      else
        StatsTotal('Active days', formatCount(totals.activeDays)),
    ],
    chart: _chartOf(frame, stats, place),
    topLists: [
      _topListOf(ItemKind.artist, 'Top artists', items),
      _topListOf(ItemKind.album, 'Top albums', items),
      _topListOf(ItemKind.track, 'Top tracks', items),
    ],
  );
}

bool _hasListens(ListeningBucket bucket) => bucket.listeningSeconds > 0;

StatsChart _chartOf(StatsFrame frame, ListeningStats stats, StatsPlace place) {
  final range = stats.range;
  final scale = ChartScale.of([
    for (final bucket in stats.buckets) bucket.listeningSeconds,
  ]);
  final unit = scale?.unit ?? ChartUnit.minutes;
  return StatsChart(
    title: '${unit.label} per ${stats.bucketUnit.name}',
    scale: scale?.labels ?? const [],
    bars: [
      for (final bucket in stats.buckets)
        _barOf(frame, bucket, stats, scale, place),
    ],
    calendar: range is LocalMonthRange
        ? StatsCalendar(
            weekdays: weekdaysFrom(place.firstWeekday),
            daysBefore:
                (range.firstDate.weekday - place.firstWeekday) %
                DateTime.daysPerWeek,
          )
        : null,
  );
}

StatsBar _barOf(
  StatsFrame frame,
  ListeningBucket bucket,
  ListeningStats stats,
  ChartScale? scale,
  StatsPlace place,
) {
  final offsetAt = place.offsetAt;
  final start = wallClockAt(bucket.startUtcMs, offsetAt);
  final hasBegun = bucket.startUtcMs < stats.capturedNowUtcMs;
  return StatsBar(
    label: switch (frame) {
      StatsFrame.day => hourOnAxis(bucket.startUtcMs, offsetAt: offsetAt),
      StatsFrame.week => DateFormat('E').format(start),
      StatsFrame.month => '${start.day}',
      StatsFrame.year => DateFormat('MMM').format(start),
      StatsFrame.allTime => '${start.year}',
    },
    spokenLabel: frame == StatsFrame.day
        ? DeviceTimeFormatter(offsetAt: offsetAt).time(bucket.startUtcMs)
        : null,
    number: hasBegun ? scale?.numberOf(bucket.listeningSeconds) ?? '0' : null,
    share: scale?.shareOf(bucket.listeningSeconds) ?? 0,
    isListed:
        stats.bucketUnit != StatsBucketUnit.hour ||
        _hasListens(bucket) ||
        start.hour % 12 == 0,
  );
}

StatsTopList _topListOf(
  ItemKind kind,
  String title,
  Map<ItemKind, List<StatsItem>> items,
) => StatsTopList(
  kind: kind,
  title: title,
  rows: [
    for (final (index, (:item, :seconds, :plays, :isGone, :canTap))
        in items[kind]!.indexed)
      StatsRow(
        id: item.id,
        rank: index + 1,
        name: switch (item) {
          ArtistItem(:final artist) => artist.name,
          AlbumItem(:final album) => albumDetailTitle(album),
          TrackItem(:final track) => trackTitleOrUnknown(track.title),
        },
        time: formatListeningTime(seconds),
        plays: playCountText(plays),
        isGone: isGone,
        canTap: canTap,
      ),
  ],
);
