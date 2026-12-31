import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/queue/queue.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/common/cover.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/page_smoke.dart';
import '../../../helpers/test_offline.dart';
import '../../player/view/player_stage.dart'
    show longArtist, longTitle, samplePosition;
import '../fake_queue_commands.dart';
import 'queue_stage.dart';

void main() {
  _smokeTests();
  _panelTests();
}

void _smokeTests() {
  testWidgets('the queue page holds in each of its states, at every width and '
      'size of text', (tester) async {
    await smokePage<QueueState>(
      tester,
      page: const QueuePage(),
      states: _states,
      statusOf: (state) => state.status,
      moreWidths: const [320, 700],
      overridesFor: (state) => _overridesFor(state, .tab),
    );
  });
}

void _panelTests() {
  testWidgets('the docked panel holds in each state of the queue', (
    tester,
  ) async {
    await smokePage<QueueState>(
      tester,
      page: const QueueDockedPanel(),
      states: _states,
      statusOf: (state) => state.status,
      moreWidths: const [414],
      overridesFor: (state) => _overridesFor(state, .docked),
    );
  });
}

List<Override> _overridesFor(QueueState state, QueuePlacement placement) => [
  queueStateProvider(placement).overrideWithBuild((_, _) => state),
  queueCommandsProvider(placement).overrideWithValue(FakeQueueCommands()),
  playerPositionProvider.overrideWithBuild((_, _) => samplePosition),
  coverArtCacheProvider.overrideWithValue(FakeCovers()),
  coverStyleProvider.overrideWithValue(CoverStyle.plain),
  offlineModeProvider.overrideWith(() => TestOffline(false)),
];

const _pageFailed = ErrorStatus(
  message: queueRowsFailedMessage,
  canRetry: true,
);

final _states = {
  'loading': noRows(const LoadingStatus()),
  'empty': noRows(const EmptyStatus()),
  'failed': noRows(
    const ErrorStatus(message: queueLoadFailedMessage, canRetry: true),
  ),
  'ready': queueWith(played: 3),
  'out of date': queueWith(
    status: const ErrorStatus(message: queueLoadFailedMessage, canRetry: true),
  ),
  'pages that could not be read': queueWith(
    played: 1,
    place: const QueuePlace(0, -60),
    beforeStatus: _pageFailed,
    afterStatus: _pageFailed,
  ),
  'long names': queueOf(
    [
      for (var index = 0; index < 3; index++)
        queueRow(
          index,
          current: 0,
          title: longTitle,
          artist: longArtist,
          canPlay: false,
          length: const Duration(hours: 11, minutes: 5),
        ),
    ],
    place: const QueuePlace(0, 0),
    headings: const [
      QueueHeading('Added by you (12,345)', index: 1),
      QueueHeading('From $longTitle · in order (12,345)', index: 2),
    ],
    queuedCount: 12345,
    queuedLength: const Duration(hours: 999),
    canClear: true,
  ),
};
