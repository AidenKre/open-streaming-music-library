import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/design/printed_line.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/fake_covers.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/osml_themes.dart';
import '../../../helpers/render_capture.dart';
import '../../../helpers/run_async_until.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart' show CoverScope, pictureIn;
import '../../../ui/design/approved_cover_pictures.dart';
import '../../../ui/design/approved_places.dart' show approvedFrameTimes;
import '../../../ui/design/motion_stage.dart' show runFor;
import '../../../ui/shell/sample_app_frame.dart'
    show expectButtonsAt, expectTextsAt;
import 'now_playing_stage.dart';
import 'player_stage.dart';

/// The section alone, with the sample content of the approved pages, at the
/// places that they have it.
void main() {
  setUpAll(loadAppFonts);

  _playingTests();
  _otherStateTests();
  _nothingPlayingTests();
}

/// Salt and Signal, the album of the approved track.
const _album = 0;

void _playingTests() {
  for (final theme in osmlThemes.keys) {
    testWidgets('the section stands where the approved pages have it, in the '
        '$theme theme', (tester) async {
      for (final MapEntry(key: frame, value: time)
          in approvedFrameTimes.entries) {
        await _draw(
          tester,
          playerWith(coverArtId: _album, shuffleOn: true),
          state: 'playing_${theme}_$frame',
          theme: theme,
          motion: true,
          time: time,
          expectDrawn: (window) => _expectPlaces(tester, window),
        );
      }
    });
  }
}

void _otherStateTests() {
  testWidgets('the parts keep their places while the track is paused and while '
      'it loads', (tester) async {
    for (final (name, first, state) in [
      (
        'paused',
        'Play',
        playerWith(coverArtId: _album, shuffleOn: true, playing: false),
      ),
      (
        'loading',
        'Pause',
        playerWith(coverArtId: _album, shuffleOn: true, loading: true),
      ),
    ]) {
      await _draw(
        tester,
        state,
        state: name,
        expectDrawn: (window) =>
            _expectPlaces(tester, window, firstButton: first),
      );
    }
  });

  testWidgets('a long title goes on in a second line and is cut there, and a '
      'track of which only the title is known has no empty words', (
    tester,
  ) async {
    await _draw(
      tester,
      playerWith(
        title: longTitle,
        artist: longArtist,
        album: longTitle,
        coverArtId: _album,
        next: (title: longTitle, artist: longArtist),
      ),
      state: 'long_names',
      expectDrawn: (window) {
        final title = [
          for (final line in nowPlayingLines(tester))
            if (longTitle.toUpperCase().contains(line.text.replaceAll('…', '')))
              line.text,
        ];
        expect(title, hasLength(2), reason: '$window');
        expect(title.last, endsWith('…'));
      },
    );
    await _draw(
      tester,
      playerWith(
        artist: null,
        album: null,
        length: null,
        source: null,
        next: null,
        canGoToAlbum: false,
        canGoToArtist: false,
      ),
      state: 'only_a_title',
      expectDrawn: (window) => expect(
        {
          for (final line in nowPlayingLines(tester))
            // Beside them stand the signs of the buttons.
            if (line.text.contains(RegExp('[A-Za-z]{2}'))) line.text,
        },
        {
          'No cover',
          'NOW PLAYING  ·  1:48',
          ...window == phoneWindow ? ['NIGHT', 'DRIVE'] : ['NIGHT DRIVE'],
          'PAUSE',
          'OPEN PLAYER',
        },
        reason: '$window',
      ),
    );
  });
}

void _nothingPlayingTests() {
  testWidgets('with nothing playing its words stand where the title does, '
      'beside the empty cover', (tester) async {
    for (final (name, state) in [
      ('nothing_playing', nothingPlaying()),
      ('nothing_playing_hint', nothingPlaying(.libraryEmpty)),
    ]) {
      await _draw(
        tester,
        state,
        state: name,
        expectDrawn: (window) {
          final isPhone = window == phoneWindow;
          expect(
            tester.getCenter(find.byType(CoverPlaceholder)),
            offsetMoreOrLessEquals(
              isPhone ? const Offset(94, 214) : const Offset(182, 218),
              epsilon: 2,
            ),
          );
          expect(
            nowPlayingLines(tester).first.rect.left,
            closeTo(isPhone ? 196 : 352, 2),
          );
        },
      );
    }
  });
}

/// Draws the section in [state] in both windows, and calls [expectDrawn] once
/// its cover is there and [time] has gone by.
Future<void> _draw(
  WidgetTester tester,
  PlayerState player, {
  required String state,
  String theme = 'dark',
  bool motion = false,
  Duration time = Duration.zero,
  required void Function(Size window) expectDrawn,
}) async {
  late final ui.Image picture;
  await tester.runAsync(
    () async => picture = await approvedCoverPicture(_album),
  );
  final covers = FakeCovers(ready: {_album: picture});
  for (final window in [phoneWindow, desktopWindow]) {
    await captureRenders(
      tester,
      page: 'now_playing',
      state: state,
      widths: [window.width],
      height: window.height,
      builder: (_) => ProviderScope(
        overrides: playerOverrides(player),
        child: CoverScope(
          covers: covers,
          offline: TestOffline(false),
          style: .asciiFullColor,
          motion: motion,
          child: osmlApp(osmlThemes[theme]!, const NowPlayingPlace()),
        ),
      ),
      beforeCapture: (tester) async {
        if (player.track?.coverArtId != null) {
          await runAsyncUntil(
            tester,
            () => pictureIn(tester) != null,
            reason: 'the cover to have its picture',
          );
        }
        await runFor(tester, time);

        expect(tester.takeException(), isNull);
        expectDrawn(window);
      },
    );
  }
}

/// Checks that each part is where the approved page for [window] has it.
void _expectPlaces(
  WidgetTester tester,
  Size window, {
  String firstButton = 'Pause',
}) {
  final (:cover, :line, :texts, :buttons) = window == phoneWindow
      ? _phonePlaces
      : _desktopPlaces;
  expect(
    tester.getCenter(find.byType(Cover)),
    offsetMoreOrLessEquals(cover.center, epsilon: 2),
  );
  expect(tester.getSize(find.byType(Cover)), cover.size);

  final progress = tester.getRect(find.byType(PrintedLine));
  expect(progress.left, closeTo(line.left, 2));
  expect(progress.right, closeTo(line.right, 2));
  expect(progress.center.dy, closeTo(line.middle, 2));

  expectTextsAt(tester, texts);
  expectButtonsAt(tester, {
    for (final MapEntry(key: name, value: at) in buttons.entries)
      name == 'Pause' ? firstButton : name: at,
  });
}

const _source = 'From album: Salt and Signal  ·  shuffled';

typedef _Places = ({
  Rect cover,
  ({double left, double right, double middle}) line,
  Map<String, Offset> texts,
  Map<String, Rect> buttons,
});

const _Places _phonePlaces = (
  cover: Rect.fromLTWH(26, 146, 136, 136),
  line: (left: 22, right: 368, middle: 330),
  texts: {
    'NOW PLAYING  ·  1:48 OF 4:12': Offset(20, 116),
    'NIGHT': Offset(196, 138.8),
    'DRIVE': Offset(196, 180.8),
    'Mira Velde': Offset(198, 238),
    'Salt and Signal': Offset(198, 258),
    _source: Offset(22, 298),
  },
  buttons: {
    'Pause': Rect.fromLTWH(20, 350, 150, 44),
    'Open player': Rect.fromLTWH(182, 350, 188, 44),
  },
);

const _Places _desktopPlaces = (
  cover: Rect.fromLTWH(64, 100, 236, 236),
  line: (left: 352, right: 772, middle: 238),
  texts: {
    'NOW PLAYING  ·  1:48 OF 4:12': Offset(354, 104),
    'NIGHT DRIVE': Offset(352, 117.5),
    'Mira Velde': Offset(354, 184),
    _source: Offset(354, 207),
    'Next: Glass Harbour  ·  Halcyon Pier': Offset(354, 322),
    'Salt and Signal': Offset(66, 372),
  },
  buttons: {
    'Pause': Rect.fromLTWH(352, 260, 150, 44),
    'Open player': Rect.fromLTWH(516, 260, 176, 44),
    'Go to album': Rect.fromLTWH(352, 346, 147, 44),
    'Go to artist': Rect.fromLTWH(513, 346, 155.2, 44),
  },
);
