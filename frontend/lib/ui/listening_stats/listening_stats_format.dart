import 'package:frontend/models/listening_stats.dart';
import 'package:intl/intl.dart';

/// The selector label of a range.
String rangeLabel(StatsRange range) => switch (range) {
  RollingDaysRange(:final days) => '$days days',
  ThisUtcYearRange() => 'This year',
  UtcYearRange(:final year) => '$year',
  AllTimeRange() || LocalAllTimeRange() => 'All time',
  LocalPeriodRange(:final firstDate) => DateFormat('d MMM y').format(firstDate),
};

/// The UTC date (day unit) or month (month unit) a bucket starts on.
String bucketLabel(int startUtcMs, StatsBucketUnit unit) {
  final at = DateTime.fromMillisecondsSinceEpoch(startUtcMs, isUtc: true);
  return switch (unit) {
    StatsBucketUnit.hour => DateFormat('d MMM y, HH:00').format(at),
    StatsBucketUnit.day => DateFormat('d MMM y').format(at),
    StatsBucketUnit.month => DateFormat('MMM y').format(at),
    StatsBucketUnit.year => DateFormat('y').format(at),
  };
}

/// A captured instant, in UTC, labelled as such.
String formatUtcInstant(int utcMs) {
  final at = DateTime.fromMillisecondsSinceEpoch(utcMs, isUtc: true);
  return '${DateFormat('d MMM y, HH:mm').format(at)} UTC';
}

const _monthNames = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// The English name of the UTC month a bucket starts in.
String recapMonthName(ListeningBucket b) =>
    _monthNames[DateTime.fromMillisecondsSinceEpoch(
          b.startUtcMs,
          isUtc: true,
        ).month -
        1];
