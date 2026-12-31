import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/models/chart_scale.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/stats_period.dart';

import 'stats_page_stage.dart';

/// The chart of [amounts], each in [unit], as the app makes it.
StatsChart _chart(
  List<double> amounts, {
  required ChartUnit unit,
  required String per,
  required List<String> labels,
  StatsCalendar? calendar,
}) {
  final seconds = [for (final amount in amounts) amount * unit.seconds];
  final scale = ChartScale.of(seconds)!;
  return StatsChart(
    title: '${scale.unit.label} per $per',
    scale: scale.labels,
    bars: [
      for (final (index, time) in seconds.indexed)
        StatsBar(
          label: labels[index],
          number: scale.numberOf(time),
          share: scale.shareOf(time),
          isListed: per != 'hour' || time > 0 || index % 12 == 0,
        ),
    ],
    calendar: calendar,
  );
}

StatsState _sample(
  StatsFrame frame,
  StatsChart chart, {
  (String title, String shortTitle)? period,
  String? since,
  required List<String> totals,
  required _Plays plays,
}) => statsState(
  frame: frame,
  period: period == null
      ? null
      : StatsPeriod(
          title: period.$1,
          shortTitle: period.$2,
          canGoNext: true,
          canGoToCurrent: true,
        ),
  numbers: numbersOf(
    chart,
    since: since,
    totals: [
      for (final (index, label) in [
        'Listening time',
        'Plays',
        'Unique tracks',
        if (frame == .day) 'Active hours' else 'Active days',
      ].indexed)
        StatsTotal(label, totals[index]),
    ],
    topLists: _topLists(plays),
  ),
);

/// The numbers of plays of the three rows of each top list.
typedef _Plays = ({List<int> artists, List<int> albums, List<int> tracks});

/// The lists of the approved pages. A play lasts three and a half minutes.
List<StatsTopList> _topLists(_Plays plays) {
  List<StatsRow> rows(List<String> names, List<int> numbers) => [
    for (final (index, name) in names.indexed)
      statsRow(
        index + 1,
        name,
        time: formatListeningTime(numbers[index] * 210),
        plays: playCountText(numbers[index]),
      ),
  ];
  return topListsOf(
    artists: rows(const [
      'Mira Velde',
      'Halcyon Pier',
      'Lantern Coast',
    ], plays.artists),
    albums: rows(const [
      'Salt and Signal',
      'Paper Hearts',
      'Quiet Hours',
    ], plays.albums),
    tracks: rows(const [
      'Salt Line',
      'Night Drive',
      'Velvet Notes',
    ], plays.tracks),
  );
}

/// The names of the 24 hours of a day.
final hoursOfDay = [
  for (var hour = 0; hour < 24; hour++)
    hourOnAxis(
      hour * Duration.millisecondsPerHour,
      offsetAt: (_) => Duration.zero,
    ),
];
final _weekdays = weekdaysFrom(DateTime.monday);
const _months = [
  ...['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun'],
  ...['Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'],
];

/// The approved pages, by the name of their frame.
final approvedStats = {
  'day': _day(
    const [
      ...[0, 0, 0, 0, 0, 0, 0, 12, 18, 6, 0, 0],
      ...[24, 9, 0, 0, 0, 7, 21, 15, 11, 0, 0, 0],
    ],
    totals: ['2 h 3 m', '31', '24', '9'],
    plays: (artists: [14, 8, 5], albums: [12, 9, 5], tracks: [3, 2, 2]),
  ),
  'week': _week(
    const [64, 38, 52, 71, 29, 88, 41],
    totals: ['6 h 23 m', '98', '61', '7'],
    plays: (artists: [41, 22, 15], albums: [36, 24, 17], tracks: [9, 6, 5]),
  ),
  'month': _sample(
    .month,
    _chart(
      const [
        ...[14, 10, 16, 31, 10, 15, 19, 10, 14, 21],
        ...[20, 17, 15, 8, 28, 15, 10, 22, 23, 27],
        ...[5, 19, 19, 19, 12, 29, 23, 25, 7, 26],
      ],
      unit: .minutes,
      per: 'day',
      labels: [for (var day = 1; day <= 30; day++) '$day'],
      calendar: StatsCalendar(weekdays: _weekdays, daysBefore: 6),
    ),
    period: ('November 2026', 'Nov 2026'),
    totals: ['8 h 49 m', '150', '84', '30'],
    plays: (artists: [78, 20, 17], albums: [42, 15, 14], tracks: [18, 7, 5]),
  ),
  'year': _sample(
    .year,
    _chart(
      const [18, 22, 31, 27, 24, 35, 29, 33, 26, 30, 38, 21],
      unit: .hours,
      per: 'month',
      labels: _months,
    ),
    period: ('2025', '2025'),
    totals: ['13 d 22 h', '5,126', '187', '301'],
    plays: (
      artists: [840, 310, 205],
      albums: [512, 290, 211],
      tracks: [96, 71, 64],
    ),
  ),
  'all_time': _sample(
    .allTime,
    _chart(
      const [140 / 24, 334 / 24, 296 / 24],
      unit: .days,
      per: 'year',
      labels: ['2024', '2025', '2026'],
    ),
    since: 'Since 14 Mar 2024',
    totals: ['32 d 2 h', '11,840', '214', '612'],
    plays: (
      artists: [1980, 740, 510],
      albums: [1210, 690, 544],
      tracks: [212, 171, 164],
    ),
  ),
};

StatsState _day(
  List<double> minutes, {
  required List<String> totals,
  required _Plays plays,
}) => _sample(
  .day,
  _chart(minutes, unit: .minutes, per: 'hour', labels: hoursOfDay),
  period: ('Tue 1 Dec 2026', 'Tue 1 Dec'),
  totals: totals,
  plays: plays,
);

StatsState _week(
  List<double> minutes, {
  required List<String> totals,
  required _Plays plays,
}) => _sample(
  .week,
  _chart(minutes, unit: .minutes, per: 'day', labels: _weekdays),
  period: ('23 - 29 Nov 2026', '23-29 Nov'),
  totals: totals,
  plays: plays,
);

/// December 2026 on its third day.
final thisMonth = _sample(
  .month,
  _chart(
    const [22, 9, 13],
    unit: .minutes,
    per: 'day',
    labels: const ['1', '2', '3'],
    calendar: StatsCalendar(weekdays: _weekdays, daysBefore: 1),
  ).withDaysToCome(28),
  period: ('December 2026', 'Dec 2026'),
  totals: ['0 h 44 m', '11', '9', '3'],
  plays: (artists: [6, 3, 2], albums: [5, 3, 1], tracks: [3, 2, 1]),
);

extension on StatsChart {
  /// With [count] more days, which have not begun.
  StatsChart withDaysToCome(int count) => StatsChart(
    title: title,
    scale: scale,
    calendar: calendar,
    bars: [
      ...bars,
      for (var i = 0; i < count; i++)
        statsBar('${bars.length + 1 + i}', null, 0),
    ],
  );
}

/// A day of much listening.
final heavyDay = _day(
  const [
    ...[0, 0, 0, 0, 0, 0, 0, 25, 40, 45, 0, 0],
    ...[50, 44, 0, 0, 0, 0, 38, 52, 58, 20, 0, 0],
  ],
  totals: ['6 h 12 m', '95', '71', '9'],
  plays: (artists: [31, 22, 14], albums: [24, 19, 12], tracks: [4, 3, 3]),
);

/// A week whose days are told in hours.
final heavyWeek = _week(
  const [288, 336, 234, 384, 306, 474, 372],
  totals: ['39 h 54 m', '614', '118', '7'],
  plays: (artists: [168, 112, 84], albums: [96, 74, 61], tracks: [24, 19, 17]),
);
