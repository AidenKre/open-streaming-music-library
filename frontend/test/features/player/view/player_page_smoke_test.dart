import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/sound_levels.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/fake_covers.dart';
import '../../../helpers/page_smoke.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart' show CoverScope;
import '../../queue/view/queue_stage.dart' show noRows;
import 'player_page_stage.dart';
import 'player_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _smokeTests();
  _rowTests();
  _lowWindowTests();
}

/// Everything at its longest.
final _fullest = playerWith(
  title: longTitle,
  artist: longArtist,
  album: longTitle,
  shuffleOn: true,
  repeatMode: .one,
  unsupportedCodec: unsupportedCodecSentence('ALAC'),
);

typedef _Shown = ({PlayerState player, PlayerFacts facts, QueueState? queue});

/// The artist of the album is another than that of the track. A line that is
/// cut to its first fact is then not taken for the name of the other.
const _facts = PlayerFacts(
  format: 'FLAC · 44.1 kHz',
  place: 'Track 2 of 11',
  album: ['Various Artists', '2019', '11 tracks', '41 min'],
);

_Shown _with(
  PlayerState player, {
  PlayerFacts facts = _facts,
  QueueState? queue,
}) => (player: player, facts: facts, queue: queue);

void _smokeTests() {
  testWidgets('the page holds in each state, at every width and size of text', (
    tester,
  ) async {
    await smokePage<_Shown>(
      tester,
      page: CoverScope(
        covers: FakeCovers(),
        offline: TestOffline(false),
        child: const PlayerPage(),
      ),
      states: {
        'playing': _with(playerWith()),
        'loading': _with(playerWith(loading: true)),
        'everything long': _with(_fullest),
        'with the picture of the sound': _with(
          playerWith(
            title: longTitle,
            artist: longArtist,
            unsupportedCodec: unsupportedCodecSentence('ALAC'),
            visualizerRuns: true,
          ),
        ),
        'only a title': _with(
          playerWith(
            artist: null,
            album: null,
            length: null,
            source: null,
            canGoToAlbum: false,
            canGoToArtist: false,
          ),
          facts: noFacts,
        ),
        'over a day': _with(playerWith(length: const Duration(hours: 100))),
        for (final hint in [null, ...NothingPlayingHint.values])
          'nothing playing, ${hint?.name}': _with(
            nothingPlaying(hint),
            facts: noFacts,
            queue: noRows(const EmptyStatus()),
          ),
      },
      statusOf: null,
      overridesFor: (shown) => [
        ...playerOverrides(shown.player),
        ...factsAndQueue(tester, facts: shown.facts, queue: shown.queue),
        if (shown.player.visualizerRuns) ...[
          visualizerPlayingProvider.overrideWithValue(false),
          visualizerLevelsProvider.overrideWithBuild(
            (_, _) => const LevelBuffer.empty(),
          ),
        ],
      ],
      moreWidths: [320, 700],
    );
  });
}

void _rowTests() {
  for (final size in const [Size(320, 700), Size(1000, 800)]) {
    testWidgets('at ${size.width.round()} px and 130% text the transport and '
        'the speaker stand in one row, apart from each other', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await PlayerPageStage(tester, _fullest).show(window: size);

      final row = [
        for (final button in playerButtons(tester))
          tester.getRect(find.byWidget(button)),
      ];
      expect(row, hasLength(6));
      final page = Offset.zero & size;
      for (final (at, button) in row.indexed) {
        expect(button.center.dy, closeTo(row.first.center.dy, 0.1));
        expect(page.expandToInclude(button), page);
        if (at > 0) {
          expect(button.left, greaterThanOrEqualTo(row[at - 1].right - 0.1));
        }
      }
    });
  }
}

void _lowWindowTests() {
  testWidgets('in a low wide window the page scrolls as a whole and the queue '
      'keeps room', (tester) async {
    await PlayerPageStage(tester, _fullest).show(window: const Size(1280, 480));
    expect(tester.takeException(), isNull);
    expect(playerButton('Volume').hitTestable(), findsOneWidget);
    await scrollPlayerTo(tester, 150);
    expect(find.text('Glass Harbour').hitTestable(), findsOneWidget);
  });
}
