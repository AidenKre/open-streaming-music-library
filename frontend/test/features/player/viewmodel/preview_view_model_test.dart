import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/models/audio_preview.dart';

import '../../../helpers/preview_harness.dart';

const _tenSeconds = Duration(seconds: 10);
const _end = Duration(seconds: 30);

void main() {
  _commandTests();
  _unwatchedTests();
  _stillWatchedTests();
}

/// A page that shows the preview, until the test hides or closes it.
class _Page {
  _Page() {
    view = harness.container.listen(previewStateProvider, (_, _) {});
  }

  final harness = PreviewHarness();
  late final ProviderSubscription<PreviewState> view;

  PreviewCommands get commands =>
      harness.container.read(previewCommandsProvider);

  PreviewState get state => harness.container.read(previewStateProvider);

  Future<void> playStaged() =>
      harness.startPlaying(() => commands.playStaged('i1'));
}

void _commandTests() {
  final previews = {
    'an uploaded file': (
      play: (PreviewCommands commands) => commands.playStaged('i1'),
      source: const StagedUploadPreview('i1'),
      path: '/tracks/uploads/items/i1/preview',
    ),
    'a library track': (
      play: (PreviewCommands commands) => commands.playLibraryTrack('t1'),
      source: const LibraryTrackPreview('t1'),
      path: '/tracks/t1/stream',
    ),
  };
  for (final MapEntry(key: name, value: preview) in previews.entries) {
    test('$name plays, and the state says how far it is', () async {
      final page = _Page();

      await page.harness.startPlaying(() => preview.play(page.commands));
      page.harness.engine.emitPosition(_tenSeconds);

      expect(page.harness.engine.loads.single.path, preview.path);
      expect(
        page.state,
        PreviewState(
          source: preview.source,
          status: PreviewStatus.playing,
          duration: _end,
          position: _tenSeconds,
        ),
      );
    });
  }

  test('pause, resume and seek reach the preview', () async {
    final page = _Page();
    page.commands.seek(_tenSeconds);
    await page.playStaged();
    expect(page.state.position, Duration.zero);

    page.commands.pause();
    expect(page.state.status, PreviewStatus.paused);
    page.commands.seek(_tenSeconds);
    expect(page.state.position, _tenSeconds);
    page.commands.resume();
    expect(page.state.status, PreviewStatus.playing);

    expect(page.harness.engine.pauses, 1);
    expect(page.harness.engine.plays, 2);
    expect(page.harness.engine.seeks, const [_tenSeconds]);
  });

  test('close ends the preview', () async {
    final page = _Page();
    await page.playStaged();

    page.commands.close();
    await page.harness.until(PreviewStatus.idle);

    expect(page.harness.engine.disposed, isTrue);
    expect(page.state, const PreviewState());
  });

  test('a preview that cannot play says why', () async {
    final page = _Page();
    page.harness.offline = true;

    page.commands.playStaged('i1');
    await page.harness.until(PreviewStatus.needsConnection);

    expect(page.state.message, 'Preview needs a connection');
  });
}

void _unwatchedTests() {
  test('the preview is closed when its last page goes', () async {
    final page = _Page();
    await page.playStaged();

    page.view.close();
    await page.harness.until(PreviewStatus.idle);

    expect(page.harness.engine.disposed, isTrue);
    expect(page.harness.focus.holder, isNull);
  });

  test('the preview is closed when its page is no longer drawn', () async {
    final page = _Page();
    await page.playStaged();

    page.view.pause();
    await page.harness.until(PreviewStatus.idle);
    expect(page.harness.engine.disposed, isTrue);

    page.view.resume();
    expect(page.view.read(), const PreviewState());
  });

  test('a preview that starts while its page is not drawn is closed', () async {
    final page = _Page();
    // Asking for the commands counts as showing the preview for a moment.
    final commands = page.commands;
    page.view.pause();
    await page.harness.container.pump();
    await pumpEventQueue();

    commands.playStaged('i1');
    expect(page.harness.playerState.status, PreviewStatus.loading);
    await page.harness.until(PreviewStatus.idle);

    expect(page.harness.playerState, const PreviewState());
  });

  for (final (name, closeFirst) in <(String, void Function(_Page))>[
    ('closed by hand', (page) => page.commands.close()),
    ('closed by a tab switch', (page) => page.view.pause()),
  ]) {
    test('a page whose preview was $name ends no later one', () async {
      final page = _Page();
      await page.playStaged();
      closeFirst(page);
      await page.harness.until(PreviewStatus.idle);
      final player = page.harness.player;
      await page.harness.startPlaying(
        () => player.play(const LibraryTrackPreview('elsewhere')),
      );

      page.view.close();
      await page.harness.container.pump();
      await pumpEventQueue();

      expect(page.harness.container.exists(previewStateProvider), isFalse);
      expect(page.harness.playerState.status, PreviewStatus.playing);
      expect(page.harness.engine.disposed, isFalse);
    });
  }
}

void _stillWatchedTests() {
  test('a view model that builds again for each new position does not end the '
      'preview', () async {
    final page = _Page();
    final shown = Provider.autoDispose<Duration?>(
      (ref) => ref.watch(previewStateProvider).position,
    );
    final container = page.harness.container;
    final positions = <Duration?>[];
    container.listen(shown, (_, next) => positions.add(next));
    page.view.close();

    await page.playStaged();
    for (final seconds in [1, 2]) {
      page.harness.engine.emitPosition(Duration(seconds: seconds));
      await container.pump();
      await pumpEventQueue();
    }

    expect(positions.last, const Duration(seconds: 2));
    expect(page.harness.playerState.status, PreviewStatus.playing);
    expect(page.harness.engine.disposed, isFalse);
  });

  test('the preview goes on while another page still shows it', () async {
    final page = _Page();
    final other = page.harness.container.listen(
      previewStateProvider,
      (_, _) {},
    );
    await page.playStaged();

    page.view.close();
    await page.harness.container.pump();
    await pumpEventQueue();
    expect(other.read().status, PreviewStatus.playing);

    other.close();
    await page.harness.until(PreviewStatus.idle);
  });
}
