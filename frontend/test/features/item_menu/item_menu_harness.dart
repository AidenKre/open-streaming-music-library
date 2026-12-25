import 'package:flutter/foundation.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/providers/conversion_available_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:riverpod/misc.dart' show Override;

import '../../helpers/activity_fakes.dart';
import '../../helpers/library_harness.dart';
import '../../helpers/steered_reads.dart';
import '../../repositories/catalog_seed.dart';

const air = AlbumScope(artistId: 4, albumId: 9);
const moth = AlbumScope(artistId: 4, albumId: 7);
const singles = AlbumScope(artistId: 4, albumId: 12);
const ann = ArtistScope(artistId: 4);
const bo = ArtistScope(artistId: 9);

/// Item menus over a small library. Ann (4) has the album Air (9) with the 12
/// tracks a1 to a12, of which 3 are on the device, the album Moth (7) with the
/// track m1, and the singles s1, on the device, and s2. Bo (9) has the album
/// Zed (4) with the track z1. So an album and an artist share each of the ids
/// 4 and 9, with other counts.
class ItemMenuHarness extends LibraryHarness {
  ItemMenuHarness._({required super.offline, required TargetPlatform platform})
    : _platform = platform;

  static Future<ItemMenuHarness> create({
    bool offline = false,
    TargetPlatform platform = TargetPlatform.iOS,
  }) async {
    final harness = ItemMenuHarness._(offline: offline, platform: platform);
    await harness.start();
    return harness;
  }

  final TargetPlatform _platform;
  final downloads = FakeDownloadManager();
  late final reads = SteeredReads(db);

  /// The codec the server converts from is that of the tracks a1 to a12.
  @override
  List<Override> get overrides => [
    capabilitiesProvider.overrideWithValue(Capabilities(platform: _platform)),
    downloadManagerProvider.overrideWithValue(downloads),
    browseRepositoryProvider.overrideWithValue(reads),
    conversionAvailableProvider.overrideWith((ref, codec) => codec == 'flac'),
  ];

  @override
  Future<void> seed(CatalogSeed seed) async {
    await seed.artist(4, 'Ann');
    await seed.artist(9, 'Bo');
    await seed.album(9, artistId: 4, name: 'Air', year: 1999);
    await seed.album(7, artistId: 4, name: 'Moth');
    await seed.album(12, artistId: 4, year: 2021, single: true);
    await seed.album(4, artistId: 9, name: 'Zed');
    for (var n = 1; n <= 12; n++) {
      await seed.track(
        'a$n',
        title: n == 1 ? 'Night Drive' : null,
        artistId: 4,
        artistName: 'Ann',
        albumId: 9,
        albumName: 'Air',
        trackNumber: n,
        art: n == 1 ? 31 : null,
        codec: 'flac',
        downloaded: n <= 3,
      );
    }
    await seed.track('m1', artistId: 4, albumId: 7, codec: 'mp3');
    await seed.track('s1', artistId: 4, albumId: 12, downloaded: true);
    await seed.track('s2', artistId: 4, albumId: 12, trackNumber: 2);
    await seed.track('z1', artistId: 9, albumId: 4);
  }

  Future<ItemMenuSubject> song(String uuid) async =>
      LibraryItemSubject(await track(uuid));

  Future<ItemMenuSubject> entry(int id, String uuid) async =>
      QueueEntrySubject(entryId: id, scope: await track(uuid));

  ItemMenuCommands commands(ItemMenuSubject subject) =>
      container.read(itemMenuCommandsProvider(subject));

  /// The first state of the menu of [subject] that [matches]. Fails with the
  /// last state when none does, and at once when the menu cannot be built.
  Future<ItemMenuState> shows(
    ItemMenuSubject subject,
    bool Function(ItemMenuState state) matches,
  ) => firstState(itemMenuStateProvider(subject), matches, describe: _describe);

  /// Opens the menu of [subject] and presses its action [kind] once that is on.
  /// The menu is taken away at once, as a view does when it closes.
  Future<void> press(ItemMenuSubject subject, ItemActionKind kind) async {
    final menu = container.listen(itemMenuStateProvider(subject), (_, _) {});
    await shows(
      subject,
      (state) => state.actions.any((a) => a.kind == kind && !a.isOff),
    );
    commands(subject).pressAction(kind);
    menu.close();
    await container.pump();
  }

  /// The question that is open after [press].
  Future<ConfirmPrompt> question(ItemMenuSubject subject) async {
    final before = container.read(activePromptProvider);
    await press(subject, ItemActionKind.deleteDownload);
    final question = await firstState(
      activePromptProvider,
      (prompt) => prompt != null && !identical(prompt, before),
      describe: (prompt) => 'the question ${prompt?.title}',
    );
    return question!;
  }

  /// Every call the menu made on the model, whatever piece it was made on.
  List<String> get calls => [
    ...actions.calls,
    ...player.calls,
    for (final jobId in conversions.cancelled) 'cancel job $jobId',
  ];
}

String _describe(ItemMenuState? state) => state == null
    ? 'nothing'
    : '${state.head?.title}, ${state.head?.subtitle}, '
          'cover ${state.head?.coverArtId}, open: ${state.isOpen}, '
          '${[for (final action in state.actions) action.kind.name]}';
