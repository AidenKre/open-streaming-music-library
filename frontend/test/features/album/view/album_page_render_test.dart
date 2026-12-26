import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/refresh_button.dart';
import 'package:frontend/ui/design/select_button.dart';
import 'package:frontend/ui/design/toner_patch.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/osml_themes.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/approved_places.dart' show approvedFrameTimes;
import '../../player/view/player_stage.dart'
    show longArtist, longTitle, playerWith;
import 'album_page_stage.dart';
import 'album_render_stage.dart';

/// The page in the frame of the app, with the sample content of the approved
/// pages, at the places that they have it.
void main() {
  setUpAll(loadAppFonts);

  _readyTests();
  _besideQueueTests();
  _scrolledTests();
  _longTitleTests();
  _statusTests();
  _markTests();
  _factTests();
  _syncLineTests();
  _listEndTests();
  _nothingOfferedTests();
}

/// The third row, which has the pointer on the approved wide pages.
const _hovered = 'sample-album-1-3';

Future<void> Function(Size window) _hoverOnWide(WidgetTester tester) =>
    (window) async {
      if (window == wideWindow) await hoverAlbumRow(tester, _hovered);
    };

void _expectSpoken(WidgetTester tester, Iterable<String> words) {
  final spoken = spokenLabels(tester).join('\n');
  for (final word in words) {
    expect(spoken, contains(word));
  }
}

void _readyTests() {
  for (final theme in osmlThemes.keys) {
    testWidgets('the page stands where the approved pages have it, in the '
        '$theme theme', (tester) async {
      await drawAlbum(
        tester,
        unsavedAlbum(),
        name: 'ready_$theme',
        theme: theme,
        prepare: _hoverOnWide(tester),
        expectDrawn: (window) => window == compactWindow
            ? _expectCompactPlaces(tester)
            : _expectWidePlaces(tester),
      );
    });
  }
}

void _expectCompactPlaces(WidgetTester tester) {
  expect(
    tester.getRect(find.byType(ItemCover)),
    rectMoreOrLessEquals(const Rect.fromLTWH(18, 58, 354, 354), epsilon: 3),
  );
  expect(find.byType(TonerPatch), findsOneWidget);
  expectButtonsAt(tester, const {
    'Back': Rect.fromLTWH(10, 4, 95.8, 44),
    'Play album': Rect.fromLTWH(18, 506, 136, 44),
    'Shuffle album': Rect.fromLTWH(166, 506, 146, 44),
    'More actions': Rect.fromLTWH(324, 506, 50, 44),
    'Download album': Rect.fromLTWH(18, 560, 153.2, 44),
    'Select': Rect.fromLTWH(274, 614, 100, 44),
    'Get info': Rect.fromLTWH(20, 412, 354, 38),
  });
  expectTextsAt(tester, const {
    '2019 · 11 tracks · 41 min · FLAC': Offset(20, 422),
    'SALT AND SIGNAL': Offset(18, 447.8),
    'Mira Velde': Offset(20, 482),
    '0 of 11 on this device': Offset(185.2, 573),
    'TRACKS  ·  11': Offset(18, 628),
    'Salt Line': Offset(50, 670),
    '3:21': Offset(50, 688),
  });
}

void _expectWidePlaces(WidgetTester tester) {
  expect(
    tester.getRect(find.byType(ItemCover)),
    rectMoreOrLessEquals(const Rect.fromLTWH(60, 136, 336, 336), epsilon: 3),
  );
  expect(find.byType(TonerPatch), findsNothing);
  _expectListButtonsOnOneLine(tester);
  expectButtonsAt(tester, const {
    'Back': Rect.fromLTWH(40, 72, 103.6, 44),
    'Go to artist': Rect.fromLTWH(62, 572, 155.2, 44),
    'Get info': Rect.fromLTWH(62, 498, 362, 57),
    'Play album': Rect.fromLTWH(470, 216, 132, 44),
    'Shuffle album': Rect.fromLTWH(616, 216, 150, 44),
    'Play next': Rect.fromLTWH(780, 216, 136, 44),
    '+ Queue': Rect.fromLTWH(930, 216, 120, 44),
    'Download album': Rect.fromLTWH(470, 274, 163.4, 44),
    'Select': Rect.fromLTWH(1110, 274, 106, 44),
  });
  expectTextsAt(tester, const {
    '2019 · 11 tracks · 41 min': Offset(62, 508),
    'FLAC · 44.1 kHz': Offset(62, 530),
    'LIBRARY  ·  ALBUM': Offset(472, 104),
    'SALT AND SIGNAL': Offset(470, 118.2),
    'Mira Velde': Offset(472, 186),
    '0 of 11 on this device': Offset(649.4, 287),
    'Salt Line': Offset(546, 350),
    'Distant Tide': Offset(546, 658),
    'PLAY NEXT': Offset(967, 438),
    '+ QUEUE': Offset(1054, 438),
  });
}

/// Checks that the frames of the buttons above the tracks have the same top,
/// exactly.
void _expectListButtonsOnOneLine(WidgetTester tester) {
  double topOf(Finder button) => tester
      .getRect(find.descendant(of: button, matching: find.byType(Box)).first)
      .top;

  final download = topOf(find.widgetWithText(Button, 'DOWNLOAD ALBUM'));
  expect(topOf(find.byType(RefreshButton)), download, reason: 'Refresh');
  expect(topOf(find.byType(SelectButton)), download, reason: 'Select');
}

void _besideQueueTests() {
  testWidgets('beside the docked queue the cover is smaller, and all buttons '
      'that play or queue stand on one line', (tester) async {
    await drawAlbum(
      tester,
      unsavedAlbum(),
      name: 'ready_docked',
      windows: const [wideWindow],
      isQueueOpen: true,
      prepare: _hoverOnWide(tester),
      expectDrawn: (_) {
        _expectListButtonsOnOneLine(tester);
        expect(
          tester.getRect(find.byType(ItemCover)),
          rectMoreOrLessEquals(
            const Rect.fromLTWH(60, 136, 236, 236),
            epsilon: 3,
          ),
        );
        expectButtonsAt(tester, const {
          'Go to artist': Rect.fromLTWH(62, 472, 155.2, 44),
          // Narrower than the approved ones, which end where '...' does here.
          'Play album': Rect.fromLTWH(334, 216, 85, 44),
          'Shuffle album': Rect.fromLTWH(429, 216, 117.7, 44),
          'Play next': Rect.fromLTWH(556.8, 216, 104.2, 44),
          '+ Queue': Rect.fromLTWH(671, 216, 85, 44),
          'More actions': Rect.fromLTWH(766, 216, 50, 44),
          'Download album': Rect.fromLTWH(334, 274, 163.4, 44),
          'Select': Rect.fromLTWH(710, 274, 106, 44),
        });
        expectTextsAt(tester, const {
          '2019 · 11 tracks · 41 min': Offset(62, 408),
          'FLAC · 44.1 kHz': Offset(62, 430),
          'LIBRARY  ·  ALBUM': Offset(336, 104),
          'SALT AND SIGNAL': Offset(334, 118.2),
          'Salt Line': Offset(410, 350),
        });
      },
    );
  });
}

void _expectSlimHead(WidgetTester tester) {
  expectButtonsAt(tester, const {
    'Back': Rect.fromLTWH(10, 4, 95.8, 44),
    'Select': Rect.fromLTWH(274, 56, 100, 44),
  });
  expectTextsAt(tester, const {
    'Salt and Signal': Offset(185, 10),
    'Mira Velde': Offset(240, 29),
    'TRACKS  ·  11': Offset(18, 70),
  });
}

void _scrolledTests() {
  testWidgets('scrolled, the slim head stands where the approved page has it, '
      'with the tracks close below', (tester) async {
    await drawAlbum(
      tester,
      albumState(),
      name: 'scrolled',
      windows: const [compactWindow],
      prepare: (_) => scrollToSlimHead(tester),
      expectDrawn: (_) {
        _expectSlimHead(tester);
        double topOf(String title) => linesReading(tester, title).first.top;
        expect(topOf('Salt Line'), inInclusiveRange(100, 130));
        expect(topOf('Velvet Notes') - topOf('Salt Line'), closeTo(96, 1));
      },
    );
  });
}

/// The tracks with the long names that they have on the approved page of
/// [window].
List<AlbumTrackRow> _longRowsIn(Size window) => [
  for (final row in approvedRows)
    albumRow(
      row.id,
      number: row.number,
      title: switch (row.number) {
        2 => longTitle,
        3 when window == wideWindow =>
          'Velvet Notes (Extended Session Take, Remastered 2024)',
        7 => 'Amber Garden (Live at the Old Harbour, 1979)',
        _ => row.title,
      },
      length: row.length,
      download: row.download,
      isPlaying: row.isPlaying,
    ),
];

Future<void> _drawLongRows(
  WidgetTester tester,
  Size window, {
  required String frame,
  required Duration time,
}) => drawAlbum(
  tester,
  albumState(rows: _longRowsIn(window)),
  name: 'long_tracks_$frame',
  windows: [window],
  player: playerWith(
    title: longTitle,
    artist: longArtist,
    coverArtId: 0,
    shuffleOn: true,
    repeatMode: .all,
  ),
  motion: true,
  time: time,
  prepare: (_) => window == compactWindow
      ? scrollToSlimHead(tester)
      : hoverAlbumRow(tester, _hovered),
  expectDrawn: (_) {
    if (window == compactWindow) {
      _expectSlimHead(tester);
      expect(linesReading(tester, 'Velvet Notes'), hasLength(1));
      return;
    }
    expectTextsAt(tester, const {
      'Salt Line': Offset(546, 350),
      '4:12': Offset(1120, 394),
      '2:43': Offset(1120, 438),
    });
  },
);

void _longTitleTests() {
  for (final MapEntry(key: frame, value: time) in approvedFrameTimes.entries) {
    testWidgets('long titles of tracks have their approved room, at $frame', (
      tester,
    ) async {
      for (final window in const [compactWindow, wideWindow]) {
        await _drawLongRows(tester, window, frame: frame, time: time);
      }
    });
  }

  testWidgets('a long title and artist of the album stay on the page', (
    tester,
  ) async {
    await drawAlbum(
      tester,
      albumState(header: longNames),
      name: 'long_title',
      expectDrawn: (window) {
        _expectSpoken(tester, [longTitle, longArtist]);
        expect(albumRowOf(approvedRows.first.id), findsOneWidget);
      },
    );
  });
}

void _statusTests() {
  for (final (name, state, says) in [
    ('loading', loadingAlbum, 'Loading'),
    ('failed', failedAlbum, albumLoadFailedMessage),
    ('gone', goneAlbum, albumGoneMessage),
  ]) {
    testWidgets('the page without an album, $name', (tester) async {
      await drawAlbum(
        tester,
        state,
        name: name,
        expectDrawn: (_) {
          _expectSpoken(tester, [says]);
          expect(find.byType(ItemCover), findsNothing);
        },
      );
    });
  }
}

void _markTests() {
  testWidgets('each track has the marks of its own state', (tester) async {
    await drawAlbum(
      tester,
      albumState(
        rows: [
          for (final row in approvedRows.take(7))
            albumRow(
              row.id,
              number: row.number,
              title: row.title,
              length: row.length,
              download: switch (row.number) {
                2 => const DownloadRunning(progress: 0.45),
                3 => const DownloadDamaged(),
                4 => const DownloadSaved(quality: '192 kbps'),
                6 => const DownloadWaiting(),
                _ => const NotDownloaded(),
              },
              isPlaying: row.number == 1,
              isConverting: row.number == 4,
              unsupportedCodec: row.number == 7 ? 'ALAC' : null,
            ),
        ],
      ),
      name: 'marks',
      prepare: (window) async {
        if (window == compactWindow) await scrollAlbumToEnd(tester);
      },
      expectDrawn: (window) {
        _expectSpoken(tester, const [
          '1, Salt Line, 3:21, Playing',
          '2, Night Drive, 4:12, Downloading 45%',
          '3, Velvet Notes, 2:43, Damaged',
          '4, Soft Moon, 3:36, Saved · 192 kbps, Converting',
          '5, Hollow Road, 4:29',
          '6, Second Sky, 4:51, Waiting',
          'Unsupported codec',
        ]);
        for (final label in ['Download', 'Download again']) {
          expect(
            find.bySemanticsLabel(label),
            window == wideWindow ? findsWidgets : findsNothing,
          );
        }
      },
    );
  });
}

void _factTests() {
  testWidgets('what is not known of the album is left out', (tester) async {
    await drawAlbum(
      tester,
      albumState(header: barelyKnown),
      name: 'facts_unknown',
      expectDrawn: (_) {
        expect(linesReading(tester, '11 tracks'), hasLength(1));
        _expectSpoken(tester, ['0 of 11 on this device']);
      },
    );
  });
}

void _syncLineTests() {
  testWidgets('the page while a sync runs says nothing of it', (tester) async {
    await drawAlbum(
      tester,
      albumState(syncLine: const SyncingLine()),
      name: 'sync_running',
      expectDrawn: (_) =>
          expect(linesReading(tester, SyncingLine.sentence), isEmpty),
    );
  });

  for (final (name, line, says) in const [
    ('failed', SyncFailedLine(), "Couldn't sync your library."),
    ('refused', SyncRefusedLine('Ask the owner.'), 'Ask the owner.'),
    ('restored', ServerRestoredLine(), ServerRestoredLine.sentence),
  ]) {
    testWidgets('the page with a sync that is $name', (tester) async {
      await drawAlbum(
        tester,
        albumState(syncLine: line),
        name: 'sync_$name',
        expectDrawn: (_) => _expectSpoken(tester, [says]),
      );
    });
  }
}

void _listEndTests() {
  for (final (name, more, says) in const [
    ('loading', LoadingStatus(), 'Loading more…'),
    (
      'failed',
      ErrorStatus(message: albumRowsFailedMessage, canRetry: true),
      albumRowsFailedMessage,
    ),
  ]) {
    testWidgets('the end of the tracks read so far, $name', (tester) async {
      await drawAlbum(
        tester,
        albumState(moreStatus: more),
        name: 'end_$name',
        prepare: (_) => scrollAlbumToEnd(tester),
        expectDrawn: (_) => _expectSpoken(tester, [says]),
      );
    });
  }
}

void _nothingOfferedTests() {
  testWidgets('the page of an album that cannot play now says why', (
    tester,
  ) async {
    const reason = 'Nothing here plays offline.';
    await drawAlbum(
      tester,
      albumState(
        header: withSaved(0),
        rows: unsavedRows,
        canPlay: false,
        playOffReason: reason,
        offersDownload: false,
        canRefresh: false,
      ),
      name: 'cannot_play',
      expectDrawn: (_) {
        _expectSpoken(tester, [reason]);
        expect(find.bySemanticsLabel('Download album'), findsNothing);
      },
    );
  });
}
