import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/playing_bars.dart';
import 'package:frontend/ui/design/marquee.dart';
import 'package:frontend/ui/design/printed_line.dart';
import 'package:frontend/ui/design/slider.dart';
import 'package:frontend/ui/shell/app_frame.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/fake_covers.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/osml_themes.dart';
import '../../../helpers/render_capture.dart';
import '../../../helpers/run_async_until.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart' show CoverScope, pictureIn;
import '../../../ui/design/approved_cover_pictures.dart';
import '../../../ui/design/approved_places.dart'
    show approvedFrameTimes, approvedLetterTolerance;
import '../../../ui/design/motion_stage.dart' show runFor;
import '../../../ui/design/print_piece.dart' show linesOf;
import 'player_stage.dart';

/// The player in the bars of the frame, with the sample content of the approved
/// pages, at the places that they have it.
void main() {
  setUpAll(loadAppFonts);

  _playingTests();
  _otherStateTests();
  _nothingPlayingTests();
  _longTitleTests();
}

/// Salt and Signal, the album of the approved track.
const _album = 0;

const _sizes = [
  (page: 'mini_player', widths: [390.0, 430.0], height: 844.0),
  (page: 'player_bar', widths: [1000.0, 1280.0], height: 800.0),
];

void _playingTests() {
  for (final size in _sizes) {
    for (final theme in osmlThemes.keys) {
      testWidgets('the ${size.page.replaceAll('_', ' ')} stands where the '
          'approved pages have it, in the $theme theme', (tester) async {
        for (final frame in approvedFrameTimes.entries) {
          await _draw(
            tester,
            playerWith(coverArtId: _album, shuffleOn: true, repeatMode: .all),
            size: size,
            state: 'playing_${theme}_${frame.key}',
            theme: theme,
            motion: true,
            time: frame.value,
            expectDrawn: (width) => _expectApproved(tester, width),
          );
        }
      });
    }
  }
}

void _otherStateTests() {
  for (final size in _sizes) {
    testWidgets('the ${size.page.replaceAll('_', ' ')} keeps its parts in '
        'their places while it is paused, and with shuffle and repeat off', (
      tester,
    ) async {
      for (final (name, state) in [
        ('paused', playerWith(coverArtId: _album, playing: false)),
        ('playing_in_order', playerWith(coverArtId: _album)),
      ]) {
        await _draw(
          tester,
          state,
          size: size,
          state: name,
          expectDrawn: (width) => _expectPlaces(tester, width),
        );
      }
    });
  }
}

void _nothingPlayingTests() {
  for (final size in _sizes) {
    testWidgets(
      'the ${size.page.replaceAll('_', ' ')} has the words of nothing '
      'playing where the title and the artist stand',
      (tester) async {
        for (final (name, state) in [
          ('nothing_playing', nothingPlaying()),
          ('nothing_playing_hint', nothingPlaying(.libraryEmpty)),
        ]) {
          await _draw(
            tester,
            state,
            size: size,
            state: name,
            expectDrawn: (width) => _expectNothingPlaying(tester, width),
          );
        }
      },
    );
  }
}

void _longTitleTests() {
  for (final size in _sizes) {
    final name = size.page.replaceAll('_', ' ');
    final state = playerWith(
      title: longTitle,
      artist: longArtist,
      coverArtId: _album,
      shuffleOn: true,
      repeatMode: .all,
    );
    testWidgets('a long title in the $name scrolls together with the artist, '
        'in the room of the approved page', (tester) async {
      for (final MapEntry(key: frame, value: time)
          in approvedFrameTimes.entries) {
        await _draw(
          tester,
          state,
          size: size,
          state: 'long_title_$frame',
          motion: true,
          time: time,
          expectDrawn: (width) {
            _expectPlaces(tester, width);
            final lines = tester.getRect(find.byType(Marquee));
            expect(lines.left, closeTo(_startsAt(width).title.dx, _tolerance));
            if (width == 390) expect(lines.width, closeTo(172, _tolerance));
            if (width == 1280) expect(lines.width, closeTo(160, _tolerance));
          },
        );
      }
    });

    testWidgets("a long title in the $name is cut with '…' where nothing may "
        'move, at the letter it is cut at in the approved page', (
      tester,
    ) async {
      for (final MapEntry(key: frame, value: time)
          in approvedFrameTimes.entries) {
        await _draw(
          tester,
          state,
          size: size,
          state: 'long_title_cut_$frame',
          time: time,
          expectDrawn: (width) => _expectCut(tester, width),
        );
      }
    });
  }
}

/// Whether [line] is the start of the long title or artist, cut with '…'.
bool _isCut(String line) {
  if (!line.endsWith('…')) return false;
  final start = line.substring(0, line.length - 1);
  return longTitle.startsWith(start) || longArtist.startsWith(start);
}

void _expectCut(WidgetTester tester, double width) {
  _expectPlaces(tester, width);
  final cut = [
    for (final line in linesOf(tester, playerSection))
      if (_isCut(line.text)) line.text,
  ];
  expect(cut, hasLength(2));
  if (width == 390) {
    expect(cut, ['Symphony No. 5 in…', 'The Philharmonic Orc…']);
  }
  if (width == 1280) {
    expect(cut, ['Symphony No. 5 i…', 'The Philharmonic…']);
    final bars = tester.getRect(find.byType(PlayingBars));
    expect(bars.left, closeTo(267, 3));
  }
}

/// Draws the frame around the section in [state] at each width of [size], and
/// calls [expectDrawn] once its cover is there and [time] has gone by.
Future<void> _draw(
  WidgetTester tester,
  PlayerState player, {
  required ({String page, List<double> widths, double height}) size,
  required String state,
  String theme = 'dark',
  bool motion = false,
  Duration time = Duration.zero,
  required void Function(double width) expectDrawn,
}) async {
  late final ui.Image picture;
  await tester.runAsync(
    () async => picture = await approvedCoverPicture(_album),
  );
  final covers = FakeCovers(ready: {_album: picture});
  await captureRenders(
    tester,
    page: size.page,
    state: state,
    widths: size.widths,
    height: size.height,
    builder: (_) => ProviderScope(
      overrides: playerOverrides(player),
      child: CoverScope(
        covers: covers,
        offline: TestOffline(false),
        style: .asciiFullColor,
        motion: motion,
        child: osmlApp(
          osmlThemes[theme]!,
          _Frame(isPlaying: player.track != null),
        ),
      ),
    ),
    beforeCapture: (tester) async {
      if (player.track != null) {
        await runAsyncUntil(
          tester,
          () => pictureIn(tester) != null,
          reason: 'the cover to have its picture',
        );
      }
      await runFor(tester, time);

      expect(tester.takeException(), isNull);
      expectDrawn(tester.getSize(find.byType(AppFrame)).width);
    },
  );
}

/// The frame of the app with the sections of the player in their places and
/// nothing else in it.
class _Frame extends StatelessWidget {
  const _Frame({required this.isPlaying});

  final bool isPlaying;

  @override
  Widget build(BuildContext context) => AppFrame(
    tab: .home,
    onSelectTab: (_) {},
    queueCount: isPlaying ? 7 : 0,
    markLettering: 'aiden music',
    markLabel: 'Aiden Music',
    miniPlayer: (_, openPlayer) => MiniPlayerSection(onOpenPlayer: openPlayer),
    playerControls: (_, openPlayer) =>
        PlayerBarSection(onOpenPlayer: openPlayer),
    onOpenPlayer: () {},
    onPressNowPlaying: isPlaying ? () {} : null,
    onPressQueue: () {},
    onAskForQueue: () {},
    onQueuePlaceChanged: (_) {},
    onBottomHeightChanged: (_) {},
    child: const SizedBox.expand(),
  );
}

/// How far a part may be from its approved place.
const _tolerance = 1.5;

/// Where the words on the screen that are [text] stand in the window.
Rect _placeOf(WidgetTester tester, String text) =>
    linesOf(tester, playerSection)
        .singleWhere((line) => line.text == text)
        .rect
        .shift(tester.getTopLeft(playerSection));

/// Where the cover stands, and the title or 'Nothing playing' begins.
({Rect cover, Offset title}) _startsAt(double width) => width < 1000
    ? (
        cover: const Rect.fromLTWH(16, 741.5, 40, 40),
        title: const Offset(66, 742.5),
      )
    : (
        cover: const Rect.fromLTWH(42, 749, 40, 40),
        title: const Offset(96, 750),
      );

/// Checks what is the same at every width: the section fills its place, the
/// cover is at its start and the buttons are 44 or 46 pixels apart at its end.
void _expectPlaces(WidgetTester tester, double width) {
  final isWide = width >= 1000;
  final section = tester.getRect(playerSection);
  expect(
    (section.top, section.bottom),
    isWide ? (738, 800) : (732, 788),
    reason: '$width',
  );
  expect(
    tester.getRect(find.byType(Cover)),
    rectMoreOrLessEquals(_startsAt(width).cover, epsilon: _tolerance),
    reason: '$width',
  );

  final middles = [
    for (final button in playerButtons(tester))
      tester.getCenter(find.byWidget(button)),
  ];
  // The wide bar has 'Now playing' and 'Queue' after them.
  final (last, apart, height) = isWide
      ? (width - 406, 46, 769.0)
      : (width - 38, 44, 761.5);
  for (final (index, middle) in middles.reversed.indexed) {
    expect(middle.dx, closeTo(last - index * apart, _tolerance));
    expect(middle.dy, closeTo(height, _tolerance));
  }
  if (isWide) {
    expect(tester.getSize(find.byType(Slider)).width, greaterThan(60));
  }
}

typedef _Line = ({double left, double right, double middle});

const _Line _phoneLine = (left: 16, right: 374, middle: 735);
const _Line _wideLine = (left: 340, right: 602, middle: 769);
const _Line _emptyWideLine = (left: 560, right: 860, middle: 769);

void _expectLine(WidgetTester tester, _Line approved) {
  final line = tester.getRect(find.byType(PrintedLine));
  expect(line.left, closeTo(approved.left, _tolerance));
  expect(line.right, closeTo(approved.right, _tolerance));
  expect(line.center.dy, closeTo(approved.middle, _tolerance));
}

/// Checks that the words begin where the title does and, at the widths of the
/// approved pages, that the empty line is where it is there.
void _expectNothingPlaying(WidgetTester tester, double width) {
  final (:cover, :title) = _startsAt(width);
  expect(
    tester.getRect(find.byType(CoverPlaceholder)),
    rectMoreOrLessEquals(cover, epsilon: _tolerance),
  );
  expect(
    _placeOf(tester, 'Nothing playing').topLeft,
    offsetMoreOrLessEquals(title, epsilon: approvedLetterTolerance),
  );
  if (width == 390) _expectLine(tester, _phoneLine);
  if (width == 1280) _expectLine(tester, _emptyWideLine);
}

const _phonePlaces = {
  'Night Drive': Offset(66, 742.5),
  'Mira Velde': Offset(66, 762.5),
};

const _widePlaces = {
  'Night Drive': Offset(96, 750),
  'Mira Velde': Offset(96, 770),
  '1:48': Offset(292, 760),
  '4:12': Offset(616, 760),
};

/// Checks what is the same at every width and, at the widths of the approved
/// pages, that each text, the line and the moving bars are where they are
/// there.
void _expectApproved(WidgetTester tester, double width) {
  _expectPlaces(tester, width);
  final texts = switch (width) {
    390 => _phonePlaces,
    1280 => _widePlaces,
    _ => const <String, Offset>{},
  };
  for (final MapEntry(key: text, value: at) in texts.entries) {
    expect(
      _placeOf(tester, text).topLeft,
      offsetMoreOrLessEquals(at, epsilon: approvedLetterTolerance),
      reason: text,
    );
  }
  if (width == 390) _expectLine(tester, _phoneLine);
  if (width == 1280) {
    _expectLine(tester, _wideLine);
    final bars = tester.getRect(find.byType(PlayingBars));
    expect(bars.left, closeTo(204, 3));
  }
}
