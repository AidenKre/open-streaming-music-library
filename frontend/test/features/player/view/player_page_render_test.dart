import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/now_playing_texts.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/printed_line.dart';
import 'package:frontend/ui/design/scrollbar.dart';
import 'package:frontend/ui/design/toner_patch.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/common/cover_stage.dart' show untilEveryPicture;
import '../../../ui/design/approved_places.dart' show approvedFrameTimes;
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;
import '../../../ui/shell/sample_app_frame.dart';
import '../../queue/view/queue_stage.dart' show noRows;
import '../../queue/view/sample_queue.dart' show coversOfQueue;
import 'player_page_stage.dart';
import 'player_stage.dart';
import 'volume_stage.dart' show volumeSign, volumeStrip;

/// The page in the frame of the app, with the sample content of the approved
/// pages and its parts at the places that they have there. It is drawn here
/// without the picture of the sound, and the approved pages also have a row of
/// buttons on a phone. Without the two, what follows stands nearer to what is
/// above it: 64 pixels nearer to the times and 127 to the queue of a phone, and
/// 162 to the queue of a wide window. The left column of a wide window stands
/// 32 pixels lower, below Close. The room of a button for a finger is as wide
/// as the way to the next.
void main() {
  setUpAll(loadAppFonts);

  _playingTests();
  _volumeTests();
  _loadingTests();
  _codecTests();
  _nothingPlayingTests();
  _phoneQueueTests();
  _wideTitleTests();
  _wideQueueTests();
}

Future<void> _draw(
  WidgetTester tester,
  PlayerState player, {
  required String name,
  List<Size> windows = const [compactWindow, wideWindow],
  String theme = 'dark',
  PlayerFacts facts = sampleFacts,
  QueueState? queue,
  int queueCount = 7,
  bool motion = false,
  Duration time = Duration.zero,
  Future<void> Function(Size window)? prepare,
  required void Function(Size window) expectDrawn,
}) async {
  for (final window in windows) {
    final tab = window == compactWindow ? ShellTab.queue : ShellTab.library;
    await drawInSampleFrame(
      tester,
      const PlayerPage(),
      page: 'player',
      name: name,
      tab: tab,
      windows: [window],
      theme: theme,
      player: player,
      queueCount: queueCount,
      hasBell: window == wideWindow,
      covers: coversOfQueue(samplePlayerQueue),
      motion: motion,
      time: time,
      overrides: [
        navigationProvider.overrideWithBuild(
          (_, _) => NavigationState(
            tab: tab,
            stacks: {
              tab: const [OpenPlayer()],
            },
          ),
        ),
        ...factsAndQueue(tester, facts: facts, queue: queue),
      ],
      prepare: prepare,
      expectDrawn: expectDrawn,
    );
  }
}

/// What plays on the approved pages.
PlayerState _playing({
  String title = 'Night Drive',
  bool loading = false,
  double volume = 1,
  String? unsupportedCodec,
}) => playerWith(
  title: title,
  coverArtId: 0,
  shuffleOn: true,
  repeatMode: .all,
  loading: loading,
  volume: volume,
  unsupportedCodec: unsupportedCodec,
);

typedef _Places = ({
  Rect cover,
  Rect patch,
  ({double left, double right, double middle}) line,
  Map<String, Offset> texts,
  Map<String, Rect> buttons,
});

const _Places _phonePlaces = (
  cover: Rect.fromLTWH(97, 58, 196, 196),
  patch: Rect.fromLTWH(130, -36, 150, 56),
  line: (left: 22, right: 368, middle: 406),
  texts: {
    'NIGHT DRIVE': Offset(102, 275.5),
    'Mira Velde  ·  Salt and Signal': Offset(60, 326),
    'FLAC · 44.1 kHz': Offset(135, 347),
    '1:48': Offset(22, 376),
    '4:12': Offset(332, 376),
    'shuffle on': Offset(17.8, 484),
    'repeat all': Offset(249.8, 484),
    'QUEUE': Offset(18, 526),
    '7 tracks  ·  28 min': Offset(84, 525),
    'ADDED BY YOU (5)': Offset(24, 553),
    'Glass Harbour': Offset(94, 591),
    'Static Bloom': Offset(94, 641),
  },
  buttons: {
    'Close': Rect.fromLTWH(10, 4, 105.2, 44),
    'More actions': Rect.fromLTWH(332, 4, 48, 44),
    'Shuffle': Rect.fromLTWH(22, 434, 58, 44),
    'Previous track': Rect.fromLTWH(80, 434, 58, 44),
    'Pause': Rect.fromLTWH(138, 434, 58, 44),
    'Next track': Rect.fromLTWH(196, 434, 58, 44),
    'Repeat all': Rect.fromLTWH(254, 434, 58, 44),
    'Volume': Rect.fromLTWH(319, 434, 44, 44),
    'Clear': Rect.fromLTWH(288.8, 539, 77.2, 44),
  },
);

const _Places _widePlaces = (
  cover: Rect.fromLTWH(72, 136, 380, 380),
  patch: Rect.fromLTWH(40, 750, 440, 80),
  line: (left: 540, right: 1216, middle: 272),
  texts: {
    'NOW PLAYING': Offset(573.5, 23),
    'NOW PLAYING  ·  FROM ALBUM: SALT AND SIGNAL, SHUFFLED': Offset(542, 108),
    'NIGHT DRIVE': Offset(540, 119.5),
    'Mira Velde': Offset(542, 196),
    '1:48': Offset(542, 238),
    '4:12': Offset(1180, 238),
    'shuffle on': Offset(704.8, 361),
    'repeat all': Offset(984.8, 361),
    'QUEUE': Offset(542, 407),
    '7 tracks  ·  28 min': Offset(640, 406),
    'ADDED BY YOU (5)': Offset(540, 442),
    'Glass Harbour': Offset(610, 480),
    'Static Bloom': Offset(610, 524),
    'FLAC · 44.1 kHz': Offset(74, 580),
    'Track 2 of 11': Offset(335, 580),
    'Salt and Signal': Offset(74, 626),
    'Mira Velde · 2019 · 11 tracks · 41 min': Offset(74, 648),
  },
  buttons: {
    'Close': Rect.fromLTWH(40, 70, 104, 44),
    'More actions': Rect.fromLTWH(1168, 92, 48, 44),
    'Shuffle': Rect.fromLTWH(703, 312, 70, 44),
    'Previous track': Rect.fromLTWH(773, 312, 70, 44),
    'Pause': Rect.fromLTWH(843, 312, 70, 44),
    'Next track': Rect.fromLTWH(913, 312, 70, 44),
    'Repeat all': Rect.fromLTWH(983, 312, 70, 44),
    'Volume': Rect.fromLTWH(1172, 312, 44, 44),
    'Clear': Rect.fromLTWH(1134.6, 428, 81.4, 44),
    'Go to album': Rect.fromLTWH(74, 678, 147, 44),
    'Go to artist': Rect.fromLTWH(235, 678, 155.2, 44),
  },
);

/// The line of the slider, not those of the bars of the frame.
Rect _sliderLine(WidgetTester tester) => tester.getRect(
  find.descendant(
    of: find.byType(PlayerPage),
    matching: find.byType(PrintedLine),
  ),
);

void _expectPlaces(WidgetTester tester, Size window) {
  final (:cover, :patch, :line, :texts, :buttons) = window == compactWindow
      ? _phonePlaces
      : _widePlaces;
  final drawn = find.descendant(
    of: find.byType(PlayerPage),
    matching: find.byType(Cover),
  );
  expect(tester.getSize(drawn.first), cover.size);
  expect(
    tester.getCenter(drawn.first),
    offsetMoreOrLessEquals(cover.center, epsilon: 2),
  );
  final slider = _sliderLine(tester);
  expect(slider.left, closeTo(line.left, 2));
  expect(slider.right, closeTo(line.right, 2));
  expect(slider.center.dy, closeTo(line.middle, 2));
  expectTextsAt(tester, texts);
  expectButtonsAt(tester, buttons);
  expect(
    tester.getRect(find.byType(TonerPatch)),
    rectMoreOrLessEquals(patch, epsilon: 2),
  );
}

void _playingTests() {
  testWidgets('the page stands where the approved one has it, at each of its '
      'times', (tester) async {
    for (final MapEntry(key: frame, value: time)
        in approvedFrameTimes.entries) {
      await _draw(
        tester,
        _playing(),
        name: 'playing_dark_$frame',
        motion: true,
        time: time,
        expectDrawn: (window) => _expectPlaces(tester, window),
      );
    }
  });

  testWidgets('the page in the light theme', (tester) async {
    await _draw(
      tester,
      _playing(),
      name: 'playing_light',
      theme: 'light',
      expectDrawn: (window) => _expectPlaces(tester, window),
    );
  });
}

void _volumeTests() {
  testWidgets('with the volume open its strip is a line of its own on a phone '
      'and moves the queue down, and lies over the queue on a wide page', (
    tester,
  ) async {
    await _draw(
      tester,
      _playing(volume: 0.7),
      name: 'volume_open',
      prepare: (_) => tester.tap(volumeSign),
      expectDrawn: (window) {
        final isPhone = window == compactWindow;
        expect(
          tester.getRect(volumeStrip),
          rectMoreOrLessEquals(
            isPhone
                ? const Rect.fromLTWH(12, 502, 353, 40)
                : const Rect.fromLTWH(928, 378, 292, 44),
            epsilon: 3,
          ),
        );
        expectTextsAt(tester, {
          'QUEUE': isPhone ? const Offset(18, 578) : const Offset(542, 407),
        });
      },
    );
  });
}

void _loadingTests() {
  testWidgets('while the track loads only the slider is another', (
    tester,
  ) async {
    await _draw(
      tester,
      _playing(loading: true),
      name: 'loading',
      expectDrawn: (window) => _expectPlaces(tester, window),
    );
  });
}

void _codecTests() {
  testWidgets('the sentence on a codec that this device cannot play stands '
      'between the words under the buttons and the queue', (tester) async {
    await _draw(
      tester,
      _playing(unsupportedCodec: 'ALAC'),
      name: 'codec_sentence',
      expectDrawn: (window) {
        final sentence = tester.getRect(
          find.text(
            'This device can’t play ALAC. Online it streams transcoded; '
            'offline it is skipped.',
          ),
        );
        final words = linesReading(tester, 'shuffle on').single;
        final queue = linesReading(tester, 'QUEUE').single;
        expect(sentence.top, greaterThan(words.bottom), reason: '$window');
        expect(sentence.bottom, lessThan(queue.top), reason: '$window');
      },
    );
  });
}

void _nothingPlayingTests() {
  testWidgets('with nothing playing the place of the cover is empty, the '
      'sentence stands below the title, and there is nothing of a track', (
    tester,
  ) async {
    for (final (name, player, sentence) in [
      ('nothing_playing', nothingPlaying(), null),
      (
        'nothing_playing_hint',
        nothingPlaying(.libraryEmpty),
        NothingPlayingHint.libraryEmpty.sentence,
      ),
    ]) {
      await _draw(
        tester,
        player,
        name: name,
        facts: noFacts,
        queue: noRows(const EmptyStatus()),
        queueCount: 0,
        expectDrawn: (window) {
          final title = linesReading(tester, 'NOTHING PLAYING').first;
          final cover = tester.getRect(
            find
                .descendant(
                  of: find.byType(PlayerPage),
                  matching: find.byType(CoverPlaceholder),
                )
                .first,
          );
          if (window == compactWindow) {
            expect(title.top, greaterThan(cover.bottom));
          } else {
            expect(title.left, greaterThan(cover.right));
          }
          if (sentence != null) {
            final hint = tester.getRect(find.text(sentence).first);
            expect(hint.top, greaterThanOrEqualTo(title.bottom - 12));
          }
          expectTextsAt(tester, {
            '0:00': Offset(
              window == compactWindow ? 22 : 542,
              linesReading(tester, '--:--').single.top,
            ),
          });
          expect(find.textContaining('Nothing queued.'), findsOneWidget);
          for (final absent in ['More actions', 'Go to album', 'Clear']) {
            expect(buttonNamed(absent), findsNothing, reason: absent);
          }
        },
      );
    }
  });
}

void _phoneQueueTests() {
  testWidgets('a phone that is scrolled to the queue has the track between '
      'Close and the button of its menu', (tester) async {
    await _draw(
      tester,
      _playing(),
      name: 'scrolled_to_queue',
      windows: const [compactWindow],
      prepare: (_) async {
        await scrollPlayerTo(tester, 314);
        await untilEveryPicture(tester);
      },
      expectDrawn: (_) {
        expectTextsAt(tester, const {
          'Night Drive': Offset(174, 8),
          'Mira Velde': Offset(183.5, 28),
          '1:48': Offset(22, 62),
          'shuffle on': Offset(17.8, 170),
          'QUEUE': Offset(18, 212),
        });
        expectButtonsAt(tester, const {
          'Close': Rect.fromLTWH(10, 4, 105.2, 44),
          'More actions': Rect.fromLTWH(332, 4, 48, 44),
          'Pause': Rect.fromLTWH(138, 120, 58, 44),
        });
      },
    );
  });
}

void _wideTitleTests() {
  testWidgets('a long title on a wide page is cut on its one line and leaves '
      'the button of the menu free', (tester) async {
    await _draw(
      tester,
      _playing(title: longTitle),
      name: 'long_title',
      windows: const [wideWindow],
      expectDrawn: (_) {
        final title = tester
            .widget<Display>(
              find.descendant(
                of: find.byType(NowPlayingTitle),
                matching: find.byType(Display),
              ),
            )
            .text;
        expect(title, startsWith('SYMPHONY NO. 5 IN C'));
        expect(title, endsWith('…'));
        expect(
          tester.getTopLeft(find.byType(NowPlayingTitle)).dx,
          closeTo(540, 3),
        );
        expectTextsAt(tester, const {'Mira Velde': Offset(542, 196)});
        expect(buttonNamed('More actions').hitTestable(), findsOneWidget);
      },
    );
  });
}

void _wideQueueTests() {
  testWidgets('the queue of a wide page scrolls in its own area, and nothing '
      'else moves', (tester) async {
    await _draw(
      tester,
      _playing(),
      name: 'queue_scrolled',
      windows: const [wideWindow],
      prepare: (_) async {
        final queue = find.descendant(
          of: find.byType(PlayerPage),
          matching: find.byType(OsmlScrollbar),
        );
        await tester.dragFrom(
          tester.getCenter(queue.last),
          const Offset(0, -80),
        );
        await tester.pump();
      },
      expectDrawn: (_) {
        expect(linesReading(tester, 'QUEUE').where(_isBelowRule), isEmpty);
        expectTextsAt(tester, const {
          'NIGHT DRIVE': Offset(540, 119.5),
          'shuffle on': Offset(704.8, 361),
          'Salt and Signal': Offset(74, 626),
        });
      },
    );
  });
}

/// Whether [line] is still where the queue begins when it is not scrolled.
bool _isBelowRule(Rect line) => line.top > 400;
