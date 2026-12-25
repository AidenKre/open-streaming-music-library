import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/common/track_row.dart';
import 'package:frontend/ui/design/tick_box.dart';

/// Sheets of rows, each row named for what it shows. The keyboard comes to the
/// first row of a sheet, and a mouse stands over the second.
final rowSheets = <String, List<TrackRow> Function(ui.Image cover)>{
  'states': _states,
  'marks': _marks,
};

/// Sheets of rows in lists with more columns, and of rows as narrow as beside
/// the docked queue, each with the width of its rows.
final narrowSheets =
    <String, ({double width, List<TrackRow> Function(ui.Image cover) rows})>{
      'with_names': (width: 758, rows: _named),
      'beside_queue': (width: 494, rows: _besideQueue),
    };

const _long = 'A long title, Symphony No. 5 in C Minor, Op. 67 (Live, 1977)';

List<TrackRow> _states(ui.Image image) {
  final cover = RawImage(image: image, fit: BoxFit.fill);
  return [
    _row('With the keyboard on it'),
    _row('Under a mouse'),
    _row('Playing', isPlaying: true),
    _row(_long, isPlaying: true),
    _row(_long),
    _row('Plays next', isNext: true),
    _row('Ticked', tickBox: .ticked),
    _row('Not ticked', tickBox: .empty),
    _row('Cannot be picked', tickBox: .unpickable),
    _row('Cannot play now', canPlay: false),
    _row('With number and cover', cover: cover),
    _row('Of a page without "more"', hasMore: false),
  ];
}

List<TrackRow> _marks(ui.Image image) {
  final cover = RawImage(image: image, fit: BoxFit.fill);
  return [
    _row('Download offered', offersDownload: true),
    _row('Damaged, under a mouse', download: const DownloadDamaged()),
    _row('With a detail', detail: 'last week'),
    _row('Waits', download: const DownloadWaiting()),
    _row('Downloads', download: const DownloadRunning(progress: 0.45)),
    _row('Has just begun', download: const DownloadRunning(progress: null)),
    _row('Saved', download: const DownloadSaved(quality: '192 kbps')),
    _row(
      'Plays, saved',
      isPlaying: true,
      download: const DownloadSaved(quality: '192 kbps'),
    ),
    _row('Of no known quality', download: const DownloadSaved(quality: null)),
    _row('Damaged', download: const DownloadDamaged(), offersDownload: true),
    _row(
      'Plays, damaged',
      isPlaying: true,
      download: const DownloadDamaged(),
      offersDownload: true,
    ),
    _row('Is converted', isConverting: true),
    _row('Another codec', unsupportedCodec: 'Opus'),
    _row('A cover, Download', number: null, cover: cover, offersDownload: true),
    _row(
      'A cover, damaged',
      number: null,
      cover: cover,
      download: const DownloadDamaged(),
      offersDownload: true,
    ),
    TrackRow(id: 'unknown', title: 'Nothing else known', onTap: (_) {}),
  ];
}

List<TrackRow> _named(ui.Image _) {
  TrackRow row(
    String title, {
    String? artist = 'Mira Velde',
    bool isPlaying = false,
    RowDownload download = const NotDownloaded(),
    bool offersDownload = false,
  }) => _row(
    title,
    artist: artist,
    album: 'Salt and Signal',
    columns: const {.artist, .album, .state},
    isPlaying: isPlaying,
    download: download,
    offersDownload: offersDownload,
  );
  const saved = DownloadSaved(quality: '192 kbps');
  return [
    row('With keyboard', offersDownload: true),
    row('Under a mouse', offersDownload: true),
    row('Download', offersDownload: true),
    row('Saved', download: saved),
    row('No artist', artist: null, download: saved),
    row('No state'),
    row('Playing', isPlaying: true),
    row('Damaged', download: const DownloadDamaged(), offersDownload: true),
  ];
}

List<TrackRow> _besideQueue(ui.Image image) {
  final cover = RawImage(image: image, fit: BoxFit.fill);
  TrackRow row(
    String title, {
    int? number,
    Widget? cover,
    RowDownload download = const NotDownloaded(),
  }) => _row(
    title,
    number: number,
    cover: cover,
    download: download,
    offersDownload: true,
  );
  return [
    row('With the keyboard on it', cover: cover),
    row('Under a mouse', number: 7),
    row('A cover, Download', cover: cover),
    row('A cover, damaged', cover: cover, download: const DownloadDamaged()),
    row(
      'A cover, saved',
      cover: cover,
      download: const DownloadSaved(quality: '192 kbps'),
    ),
    row('Download', number: 7),
    row('Damaged', number: 7, download: const DownloadDamaged()),
  ];
}

TrackRow _row(
  String title, {
  int? number = 7,
  Widget? cover,
  String? artist,
  String? album,
  Set<TrackColumn> columns = const {.state},
  String? detail,
  bool isPlaying = false,
  bool isNext = false,
  RowDownload download = const NotDownloaded(),
  bool isConverting = false,
  String? unsupportedCodec,
  bool canPlay = true,
  TickBoxLook? tickBox,
  bool hasMore = true,
  bool offersDownload = false,
}) => TrackRow(
  id: title,
  number: number,
  cover: cover,
  title: title,
  artist: artist,
  album: album,
  columns: columns,
  length: const Duration(minutes: 3, seconds: 21),
  detail: detail,
  isPlaying: isPlaying,
  isNext: isNext,
  download: download,
  isConverting: isConverting,
  unsupportedCodec: unsupportedCodec,
  canPlay: canPlay,
  tickBox: tickBox,
  ruled: true,
  actions: [
    RowAction(label: 'Play next', onTap: () {}),
    RowAction(label: 'Queue', sign: .add, onTap: () {}),
  ],
  onTap: (_) {},
  onLongPress: (_, _) {},
  onRightClick: (_, _) {},
  onMore: hasMore ? (_, _) {} : null,
  onDownload: offersDownload ? (_) {} : null,
);
