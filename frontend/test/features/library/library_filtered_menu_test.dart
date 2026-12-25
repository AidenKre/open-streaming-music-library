import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:riverpod/misc.dart' show Override;

import '../../helpers/run_async_until.dart';
import '../../helpers/short_timers.dart';
import '../../helpers/steered_library_harness.dart';
import '../../repositories/catalog_seed.dart';

/// Keeps what is put in the queue, once its tracks are read.
class _KeptRequests extends PlaybackRequests {
  _KeptRequests(super.ref, this.queued);

  final List<List<String>> queued;

  @override
  Future<PlaybackOutcome> submit(PlaybackRequest request) async {
    if (request is EnqueueOnceRead) queued.add((await request.read()).uuids);
    return const Accepted(1);
  }
}

/// The Library page and its menus with the product's own actions, over one
/// artist with 40 tracks, of which only 't17' is on this device.
class _OneOfForty extends SteeredLibraryHarness {
  _OneOfForty() : super(offline: false, codecs: const CodecSupport.unknown());

  final queued = <List<String>>[];

  @override
  Override get actionsOverride =>
      libraryActionsProvider.overrideWith(LibraryActions.new);

  @override
  List<Override> get overrides => [
    ...super.overrides,
    streamsUnavailableProvider.overrideWithValue(() => false),
    playbackRequestsProvider.overrideWith((ref) => _KeptRequests(ref, queued)),
  ];

  @override
  Future<void> seed(CatalogSeed seed) async {
    await seed.artist(6, 'Ann');
    await seed.album(9, artistId: 6, name: 'Air');
    for (var number = 1; number <= 40; number++) {
      await seed.track(
        't$number',
        artistId: 6,
        albumId: 9,
        trackNumber: number,
        downloaded: number == 17,
      );
    }
    await db.rebuildFtsIndexes();
  }

  /// Opens the menu of the only row and presses Play next.
  Future<List<String>> playNextFromMenu() async {
    final before = queued.length;
    container
        .read(libraryCommandsProvider)
        .longPressRow(
          container.read(libraryStateProvider).rows.single.id,
          .zero,
        );
    final menu = itemMenuStateProvider(
      (destinations.last as OpenItemMenu).subject,
    );
    await firstState(
      menu,
      (state) => state.actions.any(
        (action) => action.kind == ItemActionKind.playNext && !action.isOff,
      ),
      describe: (state) => '${state?.actions}',
    );
    container
        .read(
          itemMenuCommandsProvider((destinations.last as OpenItemMenu).subject),
        )
        .pressAction(ItemActionKind.playNext);
    await turnsUntil(() => queued.length > before, reason: 'a queued list');
    return queued.last;
  }
}

void main() {
  test(
    'online, Play next in the menu of an artist with 1 of 40 tracks on the '
    'device queues that one with the filter on, and all 40 without it',
    withoutShortWaits(() async {
      final h = _OneOfForty();
      await h.start();
      Future<void> shows({required bool isDownloadedOnly}) =>
          h.firstState<LibraryState>(
            libraryStateProvider,
            (state) =>
                state.status == const ReadyStatus() &&
                state.isDownloadedOnly == isDownloadedOnly,
            describe: (state) => '${state?.status}',
          );

      await shows(isDownloadedOnly: false);
      expect(await h.playNextFromMenu(), [
        for (var number = 1; number <= 40; number++) 't$number',
      ]);
      h.container.read(libraryCommandsProvider).pressDownloaded();
      await shows(isDownloadedOnly: true);
      expect(await h.playNextFromMenu(), ['t17']);
    }),
  );
}
