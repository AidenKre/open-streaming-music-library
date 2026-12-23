import 'package:flutter/widgets.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/common/track_row.dart';
import 'package:frontend/ui/design/tokens.dart';

const _compact = Size(390, 844);
const _wide = Size(1280, 800);

/// What a row of an approved page lies on.
enum RowGround { page, hovered, selected }

/// A row where an approved page has it. [words] are the texts it types, each
/// with the top left corner of its letters, and [cover] is its picture.
typedef DrawnRow = ({
  Rect at,
  TrackRow row,
  Map<String, Offset> words,
  RowGround ground,
  Rect? cover,
});

/// The track rows of an approved page. A mouse is over the one that lies on
/// [RowGround.hovered].
class DrawnRows {
  const DrawnRows(
    this.name,
    this.screen,
    this.rows, {
    double? pageWidth,
    this.paper = OsmlColor.background,
    this.moves = false,
    required this.blank,
    this.bars,
  }) : _pageWidth = pageWidth;

  final String name;
  final Size screen;
  final List<DrawnRow> Function(Widget cover) rows;
  final double? _pageWidth;

  /// What the rows stand on.
  final OsmlColor paper;

  /// Whether the approved page has frames of a title that scrolls.
  final bool moves;

  /// A part of every row with nothing typed on it, from its top left corner.
  final Rect blank;

  /// Where the bars of the playing row stand, from its top left corner. Null
  /// where the page has none.
  final Rect? bars;

  /// The width the page is laid out for. Beside the docked queue it is less
  /// than that of the screen.
  double get pageWidth => _pageWidth ?? screen.width;
}

final approvedRows = [
  DrawnRows(
    'album',
    _wide,
    (_) => _albumOnWide(left: 464, width: 758),
    blank: const Rect.fromLTWH(436, 16, 50, 10),
    bars: const Rect.fromLTWH(6, 8, 26, 26),
  ),
  DrawnRows(
    'album_beside_queue',
    _wide,
    (_) => _albumOnWide(left: 328, width: 494, saved: 'Saved'),
    pageWidth: 840,
    // Between the title and the actions there is little room.
    blank: const Rect.fromLTWH(196, 16, 30, 10),
    bars: const Rect.fromLTWH(6, 8, 26, 26),
  ),
  DrawnRows(
    'album',
    _compact,
    (_) => [_compactAlbumRow(_salt[0], top: 662)],
    blank: _blankOnCompact,
  ),
  DrawnRows(
    'marquee_rows',
    _wide,
    (_) => _albumOnWide(left: 464, width: 758, titles: _longOnWide),
    moves: true,
    blank: const Rect.fromLTWH(436, 16, 50, 10),
    bars: const Rect.fromLTWH(6, 8, 26, 26),
  ),
  DrawnRows(
    'marquee_rows',
    _compact,
    (_) => [
      for (final (index, track) in _salt.indexed)
        _compactAlbumRow(
          track,
          top: 118.0 + 48 * index,
          title: _longOnCompact[track.number],
        ),
    ],
    moves: true,
    blank: _blankOnCompact,
  ),
  DrawnRows(
    'tracks',
    _wide,
    _tracksOnWide,
    blank: const Rect.fromLTWH(400, 20, 60, 10),
    bars: const Rect.fromLTWH(1008, 12, 26, 28),
  ),
  DrawnRows(
    'tracks',
    _compact,
    _tracksOnCompact,
    blank: const Rect.fromLTWH(245, 32, 50, 8),
    bars: const Rect.fromLTWH(304, 12, 24, 32),
  ),
  DrawnRows(
    'downloaded',
    _compact,
    (_) => _downloadedOnCompact,
    blank: _blankOnCompact,
  ),
  DrawnRows(
    'queue',
    _wide,
    (cover) => _queue(cover, at: const Offset(892, 302), width: 320, pitch: 44),
    paper: .panelAlt,
    blank: const Rect.fromLTWH(220, 24, 40, 10),
  ),
  DrawnRows(
    'queue',
    _compact,
    (cover) => _queue(cover, at: const Offset(6, 319), width: 340, pitch: 50),
    paper: .panelAlt,
    blank: const Rect.fromLTWH(230, 28, 40, 10),
  ),
];

/// Right of the texts and left of '...', in the lower line.
const _blankOnCompact = Rect.fromLTWH(245, 30, 50, 8);

const _artist = 'Mira Velde';
const _album = 'Salt and Signal';
const _playing = 'Night Drive';

typedef _Track = ({int number, String title, int seconds, bool isSaved});

/// The tracks of the album on the approved pages.
const List<_Track> _salt = [
  (number: 1, title: 'Salt Line', seconds: 201, isSaved: false),
  (number: 2, title: _playing, seconds: 252, isSaved: false),
  (number: 3, title: 'Velvet Notes', seconds: 163, isSaved: false),
  (number: 4, title: 'Soft Moon', seconds: 216, isSaved: true),
  (number: 5, title: 'Hollow Road', seconds: 269, isSaved: false),
  (number: 6, title: 'Second Sky', seconds: 291, isSaved: true),
  (number: 7, title: 'Amber Garden', seconds: 205, isSaved: true),
  (number: 8, title: 'Distant Tide', seconds: 258, isSaved: false),
  (number: 9, title: 'Iron Radio', seconds: 141, isSaved: false),
  (number: 10, title: 'Dust Static', seconds: 194, isSaved: true),
  (number: 11, title: 'Blue Engine', seconds: 247, isSaved: false),
];

/// The length of each of [_salt], as it is typed.
const _lengths = [
  '3:21', '4:12', '2:43', '3:36', '4:29', '4:51', //
  '3:25', '4:18', '2:21', '3:14', '4:07',
];

const _longOnCompact = {
  2: 'Symphony No. 5 in C Minor, Op. 67 (Live, 1977)',
  7: 'Amber Garden (Live at the Old Harbour, 1979)',
};
const _longOnWide = {
  ..._longOnCompact,
  3: 'Velvet Notes (Extended Session Take, Remastered 2024)',
};

void _ignore(String _) {}
void _ignoreMenu(String _, Rect _) {}

List<RowAction> _actions() => [
  RowAction(label: 'Play next', onTap: () {}),
  RowAction(label: 'Queue', sign: .add, onTap: () {}),
];

/// The start of [title] that is on the page also where the title is cut.
String _startOf(String title) => title.split(' (').first.split(' in ').first;

String _twoDigits(int number) => number.toString().padLeft(2, '0');

/// The mark of a saved track is typed as [saved].
List<DrawnRow> _albumOnWide({
  required double left,
  required double width,
  Map<int, String> titles = const {},
  String saved = 'Saved · 192 kbps',
}) => [
  for (final (index, track) in _salt.take(8).indexed)
    _wideAlbumRow(
      track,
      title: titles[track.number] ?? track.title,
      at: Rect.fromLTWH(left, 337.0 + 44 * index, width, 44),
      saved: saved,
    ),
];

DrawnRow _wideAlbumRow(
  _Track track, {
  required String title,
  required Rect at,
  required String saved,
}) {
  final isPlaying = track.title == _playing;
  final isHovered = track.number == 3;
  final Rect(:left, :top, :right) = at;
  return (
    at: at,
    row: TrackRow(
      id: 'track-${track.number}',
      number: track.number,
      title: title,
      length: Duration(seconds: track.seconds),
      isPlaying: isPlaying,
      download: track.isSaved
          ? const DownloadSaved(quality: '192 kbps')
          : const NotDownloaded(),
      ruled: track.number < 8,
      actions: _actions(),
      onTap: _ignore,
      onLongPress: _ignoreMenu,
      onRightClick: _ignoreMenu,
      onMore: _ignoreMenu,
      onDownload: isPlaying ? null : _ignore,
    ),
    words: {
      _twoDigits(track.number): Offset(left + 34, top + 13),
      _startOf(title): Offset(left + 82, top + 13),
      if (isPlaying)
        'PLAYING': Offset(left + 256, top + 14)
      else if (track.isSaved) ...{
        '[√]': Offset(left + 246, top + 13),
        saved: Offset(left + 282, top + 13),
      } else if (!isHovered || at.width > 500) ...{
        // In a narrower row the actions lie over it.
        'v_': Offset(left + 246, top + 13),
        'Download': Offset(left + 273, top + 13),
      },
      _lengths[track.number - 1]: Offset(right - 102, top + 13),
      if (isHovered) ...{
        'PLAY NEXT': Offset(right - 255, top + 14),
        'QUEUE': Offset(right - 154, top + 14),
      },
      '[...]': Offset(right - 56, top + 13),
    },
    ground: isPlaying
        ? .selected
        : isHovered
        ? .hovered
        : .page,
    cover: null,
  );
}

DrawnRow _compactAlbumRow(_Track track, {required double top, String? title}) {
  final isPlaying = track.title == _playing;
  final name = title ?? track.title;
  final below = top + 26;
  return (
    at: Rect.fromLTWH(0, top, 390, 48),
    row: TrackRow(
      id: 'track-${track.number}',
      number: track.number,
      title: name,
      length: Duration(seconds: track.seconds),
      isPlaying: isPlaying,
      download: track.isSaved
          ? const DownloadSaved(quality: '192 kbps')
          : const NotDownloaded(),
      onTap: _ignore,
      onLongPress: _ignoreMenu,
      onRightClick: _ignoreMenu,
      onMore: _ignoreMenu,
      onDownload: _ignore,
    ),
    words: {
      _twoDigits(track.number): Offset(18, top + 8),
      _startOf(name): Offset(50, top + 8),
      _lengths[track.number - 1]: Offset(50, below),
      if (isPlaying) 'Playing': Offset(122, below),
      if (track.isSaved) 'Saved': Offset(106, below),
      '...': Offset(342.5, top + 14),
    },
    ground: isPlaying ? .selected : .page,
    cover: null,
  );
}

List<DrawnRow> _tracksOnWide(Widget cover) => [
  for (final (index, track) in _salt.take(8).indexed)
    if (186.0 + 52 * index case final top)
      (
        at: Rect.fromLTWH(42, top, 1180, 52),
        row: TrackRow(
          id: 'track-${track.number}',
          cover: cover,
          title: track.title,
          artist: _artist,
          album: _album,
          length: Duration(seconds: track.seconds),
          isPlaying: track.title == _playing,
          download: track.isSaved
              ? const DownloadSaved(quality: '192 kbps')
              : const NotDownloaded(),
          ruled: true,
          actions: _actions(),
          onTap: _ignore,
          onLongPress: _ignoreMenu,
          onRightClick: _ignoreMenu,
          onMore: _ignoreMenu,
        ),
        words: {
          track.title: Offset(102, top + 7),
          _artist: Offset(102, top + 28),
          _album: Offset(222, top + 28),
          if (track.title == _playing)
            'Playing': Offset(1081, top + 17)
          else
            _lengths[index]: Offset(track.number == 3 ? 882 : 1108, top + 17),
          if (track.number == 3) ...{
            'PLAY NEXT': Offset(940.6, top + 17),
            'QUEUE': Offset(1082, top + 17),
          },
          '...': Offset(1170, top + 17),
        },
        ground: track.number == 3 ? .hovered : .page,
        cover: Rect.fromLTWH(50, top + 6, 40, 40),
      ),
];

List<DrawnRow> _tracksOnCompact(Widget cover) => [
  for (final (index, track) in _salt.take(8).indexed)
    if (276.0 + 52 * index case final top)
      (
        at: Rect.fromLTWH(0, top, 390, 52),
        row: TrackRow(
          id: 'track-${track.number}',
          cover: cover,
          title: track.title,
          artist: _artist,
          album: _album,
          length: Duration(seconds: track.seconds),
          isPlaying: track.title == _playing,
          actions: _actions(),
          onTap: _ignore,
          onLongPress: _ignoreMenu,
          onRightClick: _ignoreMenu,
          onMore: _ignoreMenu,
        ),
        words: {
          track.title: Offset(68, top + 7),
          _artist: Offset(68, top + 28),
          _lengths[index]: Offset(188, top + 28),
          '...': Offset(338.5, top + 17),
        },
        ground: .page,
        cover: Rect.fromLTWH(16, top + 6, 40, 40),
      ),
];

final List<DrawnRow> _downloadedOnCompact = [
  for (final (index, track) in [_salt[3], _salt[5], _salt[6]].indexed)
    if (531.0 + 46 * index case final top)
      (
        at: Rect.fromLTWH(0, top, 390, 46),
        row: TrackRow(
          id: 'track-${track.number}',
          title: track.title,
          album: _album,
          length: Duration(seconds: track.seconds),
          actions: _actions(),
          onTap: _ignore,
          onLongPress: _ignoreMenu,
          onRightClick: _ignoreMenu,
          onMore: _ignoreMenu,
        ),
        words: {
          track.title: Offset(18, top + 5),
          _album: Offset(18, top + 23),
          _lengths[track.number - 1]: Offset(178, top + 23),
          '...': Offset(338.5, top + 15),
        },
        ground: .page,
        cover: null,
      ),
];

const _queued = [
  (
    title: 'Glass Harbour',
    artist: 'Halcyon Pier',
    seconds: 227,
    length: '3:47',
  ),
  (
    title: 'Static Bloom',
    artist: 'The Quiet Engines',
    seconds: 303,
    length: '5:03',
  ),
  (title: 'Tidewater', artist: 'Lantern Coast', seconds: 209, length: '3:29'),
  (
    title: 'Quiet Machines',
    artist: 'The Quiet Engines',
    seconds: 278,
    length: '4:38',
  ),
  (title: 'Amber Lines', artist: 'Oda Brink', seconds: 178, length: '2:58'),
];

/// The rows the listener added, without the x that the page sets beside each.
List<DrawnRow> _queue(
  Widget cover, {
  required Offset at,
  required double width,
  required double pitch,
}) => [
  for (final (index, track) in _queued.indexed)
    // The texts keep their distance from the middle, however high the row is.
    if ((at.dy + pitch * index, at.dy + pitch * (index + 0.5)) case (
      final top,
      final middle,
    ))
      (
        at: Rect.fromLTWH(at.dx, top, width, pitch),
        row: TrackRow(
          id: 'entry-$index',
          number: index + 1,
          cover: cover,
          title: track.title,
          artist: track.artist,
          length: Duration(seconds: track.seconds),
          onTap: _ignore,
          onLongPress: _ignoreMenu,
          onRightClick: _ignoreMenu,
        ),
        words: {
          '${index + 1}': Offset(at.dx + (width == 340 ? 18 : 8), middle - 9),
          track.title: Offset(at.dx + (width == 340 ? 88 : 78), middle - 18),
          track.artist: Offset(at.dx + (width == 340 ? 88 : 78), middle + 1),
          track.length: Offset(
            at.dx + width - (width == 340 ? 50 : 42),
            middle - 9,
          ),
        },
        ground: .page,
        cover: Rect.fromLTWH(
          at.dx + (width == 340 ? 40 : 30),
          middle - 18,
          36,
          36,
        ),
      ),
];
