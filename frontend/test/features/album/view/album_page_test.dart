import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/common/row_buttons.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_slim_head_bar.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/select_button.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/mouse.dart';
import '../../../helpers/painted_pixels.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/design/print_piece.dart' show linesOf, targetsOf;
import '../fake_album_commands.dart';
import 'album_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _commandTests();
  _offerTests();
  _hoverTests();
  _selectFrameTests();
  _trackArtistTests();
  _unsupportedCodecTests();
  _busyTests();
  _statusTests();
  _syncLineTests();
  _factTests();
  _coverTests();
  _stayingTests();
  _slimHeadTests();
  _shortListTests();
  _listEndTests();
  _moreRowsTests();
  _askedAgainTests();
  _placeTests();
}

/// Three tracks whose ids sort the other way round.
final _rows = [
  albumRow('c', number: 1, title: 'Air'),
  albumRow('b', number: 2, title: 'Birch'),
  albumRow('a', number: 3, title: 'Cedar'),
];

typedef _Touch = Future<void> Function(WidgetTester tester);

_Touch _press(String label) =>
    (tester) => tester.tap(spokenPart(label));

Finder _inRow(String id, Finder part) =>
    find.descendant(of: albumRowOf(id), matching: part);

/// In the title of the row [id], where it has no button.
Offset _onRow(WidgetTester tester, String id) =>
    tester.getRect(albumRowOf(id)).centerLeft + const Offset(70, 0);

/// What the page sent, without the places of menus and the requests for more
/// tracks.
List<String> _sent(FakeAlbumCommands commands) => [
  for (final call in commands.calls)
    if (call != 'load more') call.split(' Rect.').first,
];

const _onEveryLayout = {
  'Play album': 'play',
  'Shuffle album': 'shuffle',
  'More actions': 'more',
  'Download album': 'download',
  'Refresh': 'refresh',
  'Select': 'select',
  'Get info': 'get info',
};

const _onWideOnly = {
  'Play next': 'play next',
  '+ Queue': 'add to queue',
  'Go to artist': 'artist',
};

final _rowTouches = <String, _Touch>{
  'tap row b': (tester) => tester.tapAt(_onRow(tester, 'b')),
  'long press row b': (tester) => tester.longPressAt(_onRow(tester, 'b')),
  'right click row b': (tester) => rightClickAt(tester, _onRow(tester, 'b')),
  'row more b': (tester) =>
      tester.tap(_inRow('b', find.bySemanticsLabel('More')).first),
};

/// Those that only a hovered row of a wide layout has.
final _wideRowTouches = <String, _Touch>{
  'row download b': (tester) =>
      tester.tap(_inRow('b', find.bySemanticsLabel('Download')).first),
  'row action b playNext': (tester) => _pressAction(tester, 'PLAY NEXT'),
  'row action b addToQueue': (tester) => _pressAction(tester, '+ QUEUE'),
};

Future<void> _pressAction(WidgetTester tester, String words) async {
  final mouse = await mouseAt(tester, _onRow(tester, 'b'));
  await tester.pump();
  await tester.tap(_inRow('b', find.text(words)));
  await mouse.removePointer();
}

void _commandTests() {
  for (final (window, isWide) in [(compactWindow, false), (wideWindow, true)]) {
    testWidgets('every button and every way to touch a row sends its own '
        'command once, ${window.width} wide', (tester) async {
      final commands = await showAlbum(
        tester,
        albumState(rows: _rows),
        window: window,
      );

      for (final MapEntry(key: sends, value: touch) in {
        for (final MapEntry(key: label, value: command) in {
          ..._onEveryLayout,
          if (isWide) ..._onWideOnly,
        }.entries)
          command: _press(label),
        ..._rowTouches,
        if (isWide) ..._wideRowTouches,
      }.entries) {
        commands.calls.clear();
        commands.anchors.clear();
        await touch(tester);
        await tester.pump();
        expect(_sent(commands), [sends]);
        for (final anchor in commands.anchors) {
          final pressed = switch (sends) {
            'more' => tester.getCenter(spokenPart('More actions')),
            'row more b' => tester.getCenter(
              _inRow('b', find.byType(RowMoreButton)),
            ),
            _ => _onRow(tester, 'b'),
          };
          expect(anchor.center, offsetMoreOrLessEquals(pressed, epsilon: 0.1));
          expect(anchor.height, lessThan(80), reason: sends);
        }
      }

      if (isWide) return;
      for (final label in [..._onWideOnly.keys, 'Download']) {
        expect(find.bySemanticsLabel(label), findsNothing, reason: label);
      }
    });
  }
}

/// Presses all that plays, queues, downloads or refreshes, where it is there.
Future<void> _pressWhatIsThere(WidgetTester tester) async {
  for (final label in [
    'Play album',
    'Shuffle album',
    'Play next',
    '+ Queue',
    'Download album',
    'Download',
    'Refresh',
  ]) {
    final part = find.bySemanticsLabel(label).hitTestable();
    if (part.evaluate().isEmpty) continue;
    await tester.tap(part.first, warnIfMissed: false);
    await tester.pump();
  }
}

void _offerTests() {
  // None of the tracks is on the device: only the state says what is offered.
  AlbumState offering({
    bool play = false,
    String? because,
    bool download = false,
    bool rowDownload = false,
    bool refresh = false,
  }) => albumState(
    header: withSaved(0),
    canPlay: play,
    playOffReason: because,
    offersDownload: download,
    canRefresh: refresh,
    rows: [
      albumRow('c', title: 'Air', offersDownload: false),
      albumRow('b', title: 'Birch', offersDownload: rowDownload),
    ],
  );

  for (final (what, state, works) in [
    (
      'nothing',
      offering(because: 'Nothing here plays offline.'),
      const <String>[],
    ),
    (
      'only to play',
      offering(play: true),
      ['play', 'shuffle', 'play next', 'add to queue'],
    ),
    ('only to download', offering(download: true), ['download']),
    (
      'only to download a track',
      offering(rowDownload: true),
      ['row download b'],
    ),
    ('only to refresh', offering(refresh: true), ['refresh']),
  ]) {
    testWidgets('a state that offers $what has nothing else that works', (
      tester,
    ) async {
      final commands = await showAlbum(tester, state, window: wideWindow);

      await _pressWhatIsThere(tester);
      expect(_sent(commands), works);

      for (final (label, isThere) in [
        ('Play album', true),
        ('Shuffle album', true),
        ('Play next', true),
        ('+ Queue', true),
        ('Refresh', true),
        ('Download album', state.offersDownload),
        ('Download', state.rows.last.offersDownload),
      ]) {
        expect(
          find.bySemanticsLabel(label),
          isThere ? findsWidgets : findsNothing,
          reason: label,
        );
      }
      final spoken = spokenLabels(tester).join('\n');
      expect(spoken, contains('0 of 11 on this device'));
      expect(
        spoken.contains('Nothing here plays offline.'),
        state.playOffReason != null,
      );
    });
  }
}

void _hoverTests() {
  testWidgets('Play next and + Queue come to a hovered row only where the '
      'track can play', (tester) async {
    await showAlbum(
      tester,
      albumState(
        rows: [
          albumRow('b', title: 'Air'),
          albumRow('a', title: 'Birch', canPlay: false),
        ],
      ),
      window: wideWindow,
    );

    for (final (id, offers) in [('b', findsOneWidget), ('a', findsNothing)]) {
      final mouse = await mouseAt(tester, _onRow(tester, id));
      await tester.pump();
      for (final words in ['PLAY NEXT', '+ QUEUE']) {
        expect(_inRow(id, find.text(words)), offers, reason: '$words of $id');
      }
      await mouse.removePointer();
      await tester.pump();
    }
  });
}

void _selectFrameTests() {
  testWidgets('the frame of Select is whole at its bottom edge', (
    tester,
  ) async {
    await showAlbum(tester, albumState(), window: wideWindow);

    final button = spokenPart('Select');
    final middle = tester.getRect(button);
    final frame = Rect.fromCenter(
      center: middle.center,
      width: middle.width,
      height: 44,
    );
    final ink = tester.element(button).osml.color(.borderStrong);
    final pixels = await PaintedPixels.of(
      tester,
      find.byType(Directionality).first,
    );
    // The marks of an edge stand on it, so that half of each is outside.
    final outside = pixels.boundsOf(
      Rect.fromLTRB(
        frame.left - 4,
        frame.bottom + 0.5,
        frame.right + 4,
        frame.bottom + 5,
      ),
      (color) => colourDistance(color, ink) < 0.15,
    );
    expect(outside, isNotNull);
    expect(outside!.width, greaterThan(frame.width * 0.9));
  });
}

void _trackArtistTests() {
  for (final window in [compactWindow, wideWindow]) {
    testWidgets('a track names its artist where it has one of its own, '
        '${window.width} wide', (tester) async {
      await showAlbum(
        tester,
        albumState(
          rows: [
            albumRow('b', title: 'Air', artist: 'Guest Singer'),
            albumRow('a', title: 'Birch'),
          ],
        ),
        window: window,
      );

      for (final (id, names) in [('b', findsWidgets), ('a', findsNothing)]) {
        final artist = RegExp('Guest Singer');
        expect(
          _inRow(id, find.textContaining(artist, findRichText: true)),
          names,
        );
        expect(_inRow(id, find.bySemanticsLabel(artist)), names);
      }
    });
  }
}

void _unsupportedCodecTests() {
  for (final window in [compactWindow, wideWindow]) {
    testWidgets('a track that this device cannot play says so, '
        '${window.width} wide', (tester) async {
      await showAlbum(
        tester,
        albumState(
          rows: [
            albumRow(
              'b',
              title: 'Air',
              unsupportedCodec: 'ALAC',
              canPlay: false,
            ),
            albumRow('a', title: 'Birch', canPlay: false),
          ],
        ),
        window: window,
      );

      for (final (id, says) in [('b', findsWidgets), ('a', findsNothing)]) {
        const mark = 'Unsupported codec';
        expect(_inRow(id, find.textContaining(mark, findRichText: true)), says);
        expect(_inRow(id, find.bySemanticsLabel(RegExp(mark))), says);
      }
    });
  }
}

void _busyTests() {
  testWidgets('while an action is under way the buttons that play, queue and '
      'download show it and take no press, and the others work', (
    tester,
  ) async {
    final commands = await showAlbum(
      tester,
      albumState(isBusy: true),
      window: wideWindow,
    );

    for (final label in [
      'Play',
      'Shuffle',
      'Play next',
      '+ Queue',
      'Download album',
    ]) {
      final button = buttonNamed(label);
      expect(tester.widget<Button>(button).isBusy, isTrue, reason: label);
      await tester.tap(button, warnIfMissed: false);
      expect(_sent(commands), isEmpty, reason: label);
    }
    for (final label in ['More actions', 'Go to artist', 'Select']) {
      await tester.tap(spokenPart(label));
    }
    expect(_sent(commands), ['more', 'artist', 'select']);
  });
}

void _statusTests() {
  for (final (state, says, buttons) in [
    (loadingAlbum, 'Loading', ['button Back']),
    (goneAlbum, albumGoneMessage, ['button Back']),
    (failedAlbum, albumLoadFailedMessage, ['button Back', 'button Try again']),
  ]) {
    testWidgets("without an album to show the page says '$says' and has only "
        '${buttons.join(' and ')}', (tester) async {
      for (final window in [compactWindow, wideWindow]) {
        final commands = await showAlbum(tester, state, window: window);

        expect(spokenLabels(tester).join('\n'), contains(says));
        expect([
          for (final (:name, rect: _) in targetsOf(
            tester,
            find.byType(AlbumPage),
          ))
            if (name.startsWith('button')) name,
        ], buttons);
        if (state == failedAlbum) await tester.tap(spokenPart('Try again'));
        expect(_sent(commands), [if (state == failedAlbum) 'retry']);
      }
    });
  }
}

void _syncLineTests() {
  testWidgets('the line about the sync stands between the header and the '
      'tracks, and its button refreshes or opens the settings', (tester) async {
    for (final window in [compactWindow, wideWindow]) {
      for (final (line, says, button, sends) in const [
        (
          SyncFailedLine(),
          "Couldn't sync your library.",
          'Try again',
          'refresh',
        ),
        (ServerRestoredLine(), null, 'Settings', 'settings'),
      ]) {
        final commands = await showAlbum(
          tester,
          albumState(syncLine: line, rows: _rows),
          window: window,
        );

        if (says != null) {
          expect(spokenLabels(tester).join('\n'), contains(says));
        }
        final place = tester.getRect(spokenPart(button));
        expect(
          place.top,
          greaterThanOrEqualTo(tester.getRect(spokenPart('Select')).bottom),
        );
        expect(
          place.bottom,
          lessThanOrEqualTo(tester.getRect(albumRowOf('c')).top),
        );
        await tester.tap(spokenPart(button));
        expect(_sent(commands), [sends]);
      }
    }
  });
}

/// The lines with facts of the album, from the top.
List<String> _factLines(WidgetTester tester) => [
  for (final (:text, rect: _) in linesOf(tester, find.byType(AlbumPage)))
    if (RegExp(r'^\d+ tracks?\b| · \d+ tracks?\b|kHz|FLAC').hasMatch(text))
      text,
];

void _factTests() {
  const single = AlbumHeader(
    title: 'White Room',
    artist: 'Mira Velde',
    year: null,
    coverArtId: null,
    trackCount: 1,
    length: Duration(hours: 1, minutes: 5),
    codec: null,
    sampleRateHz: 48000,
    downloadedCount: 0,
    downloadedBytes: null,
    downloadedQuality: null,
  );

  for (final (what, window, header, lines) in [
    (
      'all facts in two lines',
      wideWindow,
      saltAndSignal,
      ['2019 · 11 tracks · 41 min', 'FLAC · 44.1 kHz'],
    ),
    (
      'the facts that fit in 390 pixels',
      compactWindow,
      saltAndSignal,
      ['2019 · 11 tracks · 41 min · FLAC'],
    ),
    (
      'the facts that fit in 320 pixels',
      const Size(320, 844),
      saltAndSignal,
      ['2019 · 11 tracks · 41 min'],
    ),
    (
      'only what is known, wide',
      wideWindow,
      single,
      ['1 track · 1 h 5 min', '48 kHz'],
    ),
    (
      'only what is known, compact',
      compactWindow,
      single,
      ['1 track · 1 h 5 min · 48 kHz'],
    ),
    (
      'one line where nothing is known of the files',
      wideWindow,
      barelyKnown,
      ['11 tracks'],
    ),
  ]) {
    testWidgets('an album shows $what', (tester) async {
      await showAlbum(tester, albumState(header: header), window: window);

      expect(_factLines(tester), lines);
      expect(spokenLabels(tester).join('\n'), isNot(contains('null')));
    });
  }

  testWidgets('a wide page is headed by the name of its tab', (tester) async {
    await showAlbum(tester, albumState(tabName: 'Home'), window: wideWindow);

    expect(find.bySemanticsLabel('Home · Album'), findsWidgets);
    expect(find.bySemanticsLabel('Library · Album'), findsNothing);
  });
}

void _coverTests() {
  testWidgets('the large cover is held by tape in the second ink, also while a '
      'track of the album plays', (tester) async {
    for (final window in [compactWindow, wideWindow]) {
      await showAlbum(tester, albumState(), window: window);

      final cover = tester.widget<ItemCover>(find.byType(ItemCover));
      expect(cover.tapeInk, OsmlColor.secondInk);
      expect(cover.isPlaying, isFalse);
    }
  });
}

void _stayingTests() {
  testWidgets('on a wide layout the cover and Go to artist are still on the '
      'screen at the end of 60 tracks', (tester) async {
    final commands = await showAlbum(
      tester,
      albumState(rows: songs(60)),
      window: wideWindow,
    );
    await scrollAlbumToEnd(tester);

    expect(albumRowOf('track 60').hitTestable(), findsOneWidget);
    final cover = tester.getRect(find.byType(ItemCover));
    expect((Offset.zero & wideWindow).expandToInclude(cover).size, wideWindow);
    await tester.tap(spokenPart('Go to artist'));
    expect(_sent(commands), ['artist']);
  });

  testWidgets('in a window 500 pixels high Go to artist can be scrolled into '
      'view', (tester) async {
    final commands = await showAlbum(
      tester,
      albumState(rows: songs(60)),
      window: const Size(1280, 500),
    );

    final button = find.bySemanticsLabel('Go to artist').hitTestable();
    while (button.evaluate().isEmpty && albumScroll(tester).extentAfter > 0) {
      await scrollAlbumTo(tester, albumScroll(tester).pixels + 50);
    }
    await tester.tap(button.first);
    expect(_sent(commands), ['artist']);
  });
}

void _slimHeadTests() {
  testWidgets('scrolled on a compact layout, the head names the album and its '
      'artist, and its Refresh and Select work', (tester) async {
    final commands = await showAlbum(
      tester,
      albumState(rows: songs(60)),
      window: compactWindow,
    );
    await scrollAlbumTo(tester, 1500);

    final head = [
      for (final (:text, :rect) in linesOf(tester, find.byType(AlbumPage)))
        if (rect.bottom < 100) text,
    ];
    expect(
      head,
      containsAll(['Salt and Signal', 'Mira Velde', 'TRACKS  ·  11']),
    );
    for (final (label, sends) in [
      ('Refresh', 'refresh'),
      ('Select', 'select'),
    ]) {
      commands.calls.clear();
      final button = spokenPart(label);
      expect(tester.getRect(button).bottom, lessThan(110));
      await tester.tap(button);
      expect(_sent(commands), [sends]);
    }
  });
}

void _shortListTests() {
  for (final padding in [0.0, 59.0]) {
    testWidgets('at the end of 3 tracks the first one is whole below the slim '
        'head, with $padding pixels of the window above the page', (
      tester,
    ) async {
      tester.view.padding = FakeViewPadding(top: padding);
      await showAlbum(tester, albumState(rows: _rows), window: compactWindow);
      await scrollAlbumToEnd(tester);

      final slimHead = find.byType(PageSlimHeadBar);
      expect(
        find.descendant(of: slimHead, matching: find.text('Mira Velde')),
        findsOneWidget,
      );
      expect(
        find
            .descendant(of: slimHead, matching: find.byType(SelectButton))
            .hitTestable(),
        findsOneWidget,
      );
      final rule = find.descendant(of: slimHead, matching: find.byType(Rule));
      expect(
        tester.getRect(albumRowOf('c')).top,
        moreOrLessEquals(tester.getRect(rule).bottom),
      );
    });
  }
}

void _listEndTests() {
  testWidgets('at the end of the first 20 of 60 tracks the page says that more '
      'are read and, after a failed read, offers to try again', (tester) async {
    AlbumState reading(LoadStatus more) => albumState(
      header: const AlbumHeader(
        title: 'Salt and Signal',
        artist: 'Mira Velde',
        year: 2019,
        coverArtId: null,
        trackCount: 60,
        length: null,
        codec: null,
        sampleRateHz: null,
        downloadedCount: 0,
        downloadedBytes: null,
        downloadedQuality: null,
      ),
      rows: songs(20),
      moreStatus: more,
    );

    for (final window in [compactWindow, wideWindow]) {
      final commands = await showAlbum(
        tester,
        reading(const LoadingStatus()),
        window: window,
      );
      await scrollAlbumToEnd(tester);
      final loading = find.text('Loading more…').hitTestable();
      expect(loading, findsOneWidget);
      expect(
        tester.getRect(loading).top,
        greaterThanOrEqualTo(tester.getRect(albumRowOf('track 20')).bottom),
      );

      await changeAlbum(
        tester,
        reading(
          const ErrorStatus(message: albumRowsFailedMessage, canRetry: true),
        ),
      );
      await scrollAlbumToEnd(tester);
      expect(albumRowOf('track 20'), findsOneWidget);
      expect(spokenLabels(tester).join('\n'), contains(albumRowsFailedMessage));
      await tester.tap(spokenPart('Try again'));
      expect(_sent(commands), ['retry']);
    }
  });
}

void _moreRowsTests() {
  testWidgets('more tracks are asked for before the last one is reached, and '
      'again once those are there, but not when the page opens', (
    tester,
  ) async {
    AlbumState holding(int count) =>
        albumState(rows: songs(count), moreStatus: const LoadingStatus());

    for (final window in [compactWindow, wideWindow]) {
      final commands = await showAlbum(tester, holding(50), window: window);
      expect(commands.calls, isEmpty);

      for (final count in [50, 100]) {
        if (count == 100) await changeAlbum(tester, holding(count));
        commands.calls.clear();
        final last = albumRowOf('track $count').hitTestable();
        while (last.evaluate().isEmpty && commands.calls.isEmpty) {
          await scrollAlbumTo(tester, albumScroll(tester).pixels + 100);
        }
        expect(last, findsNothing, reason: 'of $count');
        expect(commands.calls.toSet(), {'load more'}, reason: 'of $count');
      }
    }
  });
}

void _askedAgainTests() {
  testWidgets('at the end of the tracks more are asked for without scrolling '
      'once a failed read is tried again', (tester) async {
    AlbumState reading(LoadStatus more) =>
        albumState(rows: songs(50), moreStatus: more);

    for (final window in [compactWindow, wideWindow]) {
      final commands = await showAlbum(
        tester,
        reading(
          const ErrorStatus(message: albumRowsFailedMessage, canRetry: true),
        ),
        window: window,
      );
      await scrollAlbumToEnd(tester);
      commands.calls.clear();

      await changeAlbum(tester, reading(const LoadingStatus()));
      expect(commands.calls, ['load more'], reason: '${window.width} wide');
    }
  });
}

void _placeTests() {
  testWidgets('a page that is opened again goes back to where it was once its '
      'tracks are there', (tester) async {
    await showAlbum(
      tester,
      loadingAlbum,
      window: compactWindow,
      startOffset: 900,
    );
    await changeAlbum(tester, albumState(rows: songs(60)));

    expect(albumScroll(tester).pixels, 900);
  });
}
