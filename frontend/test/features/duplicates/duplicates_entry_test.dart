// How Possible duplicates is reached, and that listening to a copy there and
// leaving it touch nothing of the player.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/features/duplicates/duplicates.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/playback/audio_focus.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/playback/preview_player.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/duplicates/duplicates_review.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/history/click_recorder.dart';
import 'package:frontend/services/history/listen_recorder.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/ui/settings/settings_registry.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/fake_audio_focus.dart';
import '../../helpers/fake_covers.dart';
import '../../helpers/fake_duplicates_server.dart';
import '../../helpers/fake_preview_engine.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/preview_harness.dart';
import '../../helpers/pump_app.dart';
import '../../helpers/queued_destinations.dart';
import '../../helpers/stub_track_sync.dart';
import '../../helpers/test_offline.dart';
import '../../helpers/test_zones.dart';
import '../../ui/common/cover_stage.dart' show CoverScope;
import '../../ui/design/print_piece.dart' show targetsOf;
import '../../ui/shell/destination_switch_harness.dart' show pageOf;
import 'view/duplicates_page_stage.dart' show compactWindow;

void main() {
  _entryTests();
  _previewTests();
}

SettingsRow _row(ProviderContainer container) => container
    .read(settingsSectionsProvider)
    .singleWhere((section) => section.id == 'library_tools')
    .rows
    .singleWhere((row) => row.isAvailable == duplicateReviewAdvertisedProvider);

void _entryTests() {
  testWidgets('the row of the old settings opens OpenDuplicates, whose page is '
      'the new one', (tester) async {
    for (final offered in [true, false]) {
      final c = ProviderContainer(
        overrides: [
          duplicateReviewAdvertisedProvider.overrideWithValue(offered),
        ],
      );
      expect(c.read(_row(c).isAvailable!), offered);
      c.dispose();
    }
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Material(child: Builder(builder: _row(container).build)),
        ),
      ),
    );
    await tester.tap(find.text('Possible duplicates'));
    await tester.pump();
    expect(queuedDestinations(container), const [OpenDuplicates()]);
    expect(pageOf(const OpenDuplicates()), isA<DuplicatesPage>());
  });
}

void _previewTests() {
  testWidgets('Play auditions the copy without reaching the history, and '
      'leaving the page gives its engine back', (tester) async {
    final focus = AudioFocus(
      FakeAudioSessionPort(),
      timer: FakeTimers().create,
    );
    addTearDown(focus.dispose);
    final engines = <FakePreviewEngine>[];
    final touched = <String>[];
    final isShown = ValueNotifier(true);
    final container = ProviderContainer(
      overrides: [
        libraryToolsApiProvider.overrideWithValue(
          FakeDuplicatesServer([dupPair('a1', 'b1')]),
        ),
        offlineModeProvider.overrideWith(() => TestOffline(false)),
        trackSyncProvider.overrideWith(RecordingTrackSync.new),
        deleteJobsManagerProvider.overrideWithValue(FakeDeleteJobsManager()),
        serverBlockedProvider.overrideWithValue(ServerBlockedReason.none),
        zoneOffsetProvider.overrideWithValue(pacificZone),
        streamsUnavailableNowProvider.overrideWithValue(false),
        libraryTrackProvider.overrideWith((ref, uuid) => Stream.value(null)),
        libraryToolsFeatureProvider.overrideWith(
          (ref) async => const AdvertisedFeature(
            LibraryToolsFeature(
              version: 1,
              serverDelete: false,
              duplicateReview: true,
            ),
            fromCache: false,
          ),
        ),
        ...previewOverrides(focus: focus, engines: engines),
        clickRecorderProvider.overrideWith((ref) {
          touched.add('click recorder');
          throw StateError('the click recorder was reached');
        }),
        listenRecorderProvider.overrideWith((ref) {
          touched.add('listen recorder');
          throw StateError('the listen recorder was reached');
        }),
      ],
    );
    addTearDown(container.dispose);
    await pumpApp(
      tester,
      ValueListenableBuilder(
        valueListenable: isShown,
        builder: (_, shown, _) =>
            shown ? const DuplicatesPage() : const SizedBox.shrink(),
      ),
      surface: Size(compactWindow.width, 2400),
      wrap: (page, _) => UncontrolledProviderScope(
        container: container,
        child: CoverScope(
          covers: FakeCovers(),
          offline: TestOffline(false),
          child: osmlApp(.dark, page),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    final play = targetsOf(
      tester,
      find.byType(DuplicatesPage),
    ).singleWhere((target) => target.name.startsWith('button Play copy B'));
    await tester.tapAt(play.rect.center);
    await tester.pump();
    engines.single.finishLoad(const Duration(seconds: 30));
    await tester.pump();
    final state = container.read(previewPlayerProvider);
    expect(state.source, const LibraryTrackPreview('b1'));
    expect(state.status, PreviewStatus.playing);
    expect(engines.single.loads.single.path, contains('b1'));
    expect(focus.holder, AudioOutput.preview);

    isShown.value = false;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(container.read(previewPlayerProvider).status, PreviewStatus.idle);
    expect(engines.single.disposed, isTrue);
    expect(focus.holder, isNot(AudioOutput.preview));
    expect(touched, isEmpty);
    await teardownTree(tester);
  });
}
