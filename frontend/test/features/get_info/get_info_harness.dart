import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:riverpod/misc.dart' show Override, ProviderListenable;
import 'package:riverpod/riverpod.dart';

import '../../helpers/edit_outbox_harness.dart' show outboxLibrary;
import '../../helpers/edit_server.dart';
import '../../helpers/library_harness.dart';
import '../../helpers/library_seed.dart';
import '../../helpers/queued_toasts.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/steered_reads.dart';
import '../../helpers/test_sync_service.dart';
import '../../repositories/catalog_seed.dart';

/// A server that lets every tag of the app's own list be edited, and converts.
const editingServer = AppInfo(
  entities: {
    'track': EntityInfo(
      fields: defaultEditableTrackFields,
      actions: ['convert'],
    ),
  },
  conversion: ConversionCapabilities(
    targets: [ConversionTargetInfo(codec: 'opus', isLossless: false)],
    bitratePresets: [128],
  ),
);

/// A Get info page over [outboxLibrary], with the product's own edit outbox and
/// an [EditServer] that has the same library.
abstract class GetInfoEditHarness<S extends GetInfoEditState>
    extends LibraryHarness {
  GetInfoEditHarness({
    required super.offline,
    required FutureOr<AppInfo>? info,
    this.otherTracks = const [],
  }) : _info = info;

  /// Null: the app asks the server for it by itself.
  final FutureOr<AppInfo>? _info;

  /// What the library has beside [outboxLibrary].
  final List<SeedTrack> otherTracks;
  final server = EditServer();
  late final reads = SteeredReads(db);
  ProviderSubscription<S>? _page;

  ProviderListenable<S> get page;

  GetInfoCommands get commands;

  @override
  List<Override> get overrides => [
    apiClientProvider.overrideWithValue(server.http.client),
    autoVerifiedGateOverride(),
    browseRepositoryProvider.overrideWithValue(reads),
    if (_info case final info?) appInfoProvider.overrideWith((ref) => info),
  ];

  @override
  Future<void> seed(CatalogSeed seed) async {
    await seedTestBinding(db);
    await seedLibrary(db, [...outboxLibrary, ...otherTracks]);
    for (final track in otherTracks) {
      server.tracks[track.uuid] = ServerTrack(track);
    }
  }

  S get state => container.read(page);

  /// Listens to the page, as its view does until [leave], and waits until it
  /// is ready.
  Future<S> open() {
    _page = container.listen(page, (_, _) {});
    return shows((state) => state.status == const ReadyStatus());
  }

  void leave() => _page!.close();

  /// The first state of the page that [matches].
  Future<S> shows(bool Function(S state) matches) =>
      firstState(page, matches, describe: _describe);

  /// Opens the page and starts editing with the values [typed].
  Future<void> edit([Map<String, Object?> typed = const {}]) async {
    await open();
    commands.pressEdit();
    type(typed);
  }

  void type(Map<String, Object?> typed) => typed.forEach(commands.changeTag);

  /// Presses Save and waits until that is over, or has a question.
  Future<ConfirmPrompt?> save() async {
    commands.pressSave();
    return _saveEndsOrAsks();
  }

  Future<ConfirmPrompt?> _saveEndsOrAsks() async {
    await turnsUntil(
      () => !state.isSaving || prompt != null,
      reason: 'the save to end',
    );
    return prompt;
  }

  ConfirmPrompt? get prompt => container.read(activePromptProvider);

  void answer({required bool yes}) {
    final prompts = container.read(promptCommandsProvider);
    yes ? prompts.confirm(prompt!) : prompts.cancel(prompt!);
  }

  /// Says yes to the question of a save, and waits until the save is over or
  /// has the next question.
  Future<ConfirmPrompt?> agree() {
    answer(yes: true);
    return _saveEndsOrAsks();
  }

  List<ToastMessage> get toasts => queuedToasts(container);

  /// The messages shown so far.
  List<String> get messages => [
    for (final ToastMessage(:message) in toasts) message,
  ];

  /// Waits until [count] messages were shown.
  Future<List<String>> told(int count) async {
    await turnsUntil(
      () => messages.length >= count,
      reason: 'message $count after $messages',
    );
    return messages;
  }

  /// The edits that wait on this device.
  Future<List<PendingEdit>> queued() => db.select(db.pendingEdits).get();

  /// A sync brings everything as the [server] has it.
  Future<void> syncFromServer() async {
    final answer = await server.http.onChanges(0);
    await syncEntries(
      db,
      await seedTestBinding(db),
      (answer['changes']! as List).cast<Map<String, Object?>>(),
    );
  }

  /// Whether this device cannot store an edit, as on a full disk.
  Future<void> setStorageFull({required bool isFull}) => db.customStatement(
    isFull
        ? 'CREATE TRIGGER full_disk BEFORE INSERT ON pending_edits '
              "BEGIN SELECT RAISE(ABORT, 'disk full'); END"
        : 'DROP TRIGGER full_disk',
  );
}

/// The page of the track [uuid], by default 'Noon' by The Band.
class GetInfoHarness extends GetInfoEditHarness<GetInfoState> {
  GetInfoHarness._({
    required super.offline,
    required super.info,
    required super.otherTracks,
  });

  /// Not listened to yet. [info] is what the server says can be done; with null
  /// the app asks for it by itself.
  static Future<GetInfoHarness> create({
    String uuid = 'a',
    bool offline = false,
    FutureOr<AppInfo>? info = editingServer,
    List<SeedTrack> otherTracks = const [],
  }) async {
    final harness = GetInfoHarness._(
      offline: offline,
      info: info,
      otherTracks: otherTracks,
    );
    await harness.start();
    harness.opened = await harness.track(uuid);
    return harness;
  }

  late final TrackScope opened;

  @override
  ProviderListenable<GetInfoState> get page => getInfoStateProvider(opened);

  @override
  GetInfoCommands get commands =>
      container.read(getInfoCommandsProvider(opened));

  /// A sync brings [track], which another device added.
  Future<void> syncNew(SeedTrack track, {required int revision}) async =>
      syncEntries(db, await seedTestBinding(db), [
        seedTrackEntry(track, revision: revision),
      ]);

  /// Another device gives the track 'a' [title], and a sync brings that.
  Future<void> syncTitle(String title, {required int revision}) async =>
      syncEntries(db, await seedTestBinding(db), [
        seedTrackEntry(
          SeedTrack(
            uuid: 'a',
            title: title,
            artistId: 7,
            artist: 'The Band',
            albumId: 3,
            album: 'Morning',
            revision: revision,
          ),
          revision: revision,
        ),
      ]);
}

/// The page of the album or artist [opened].
class GetInfoCollectionHarness
    extends GetInfoEditHarness<GetInfoCollectionState> {
  GetInfoCollectionHarness._(
    this.opened, {
    required super.offline,
    required super.info,
    required super.otherTracks,
  });

  /// Not listened to yet.
  static Future<GetInfoCollectionHarness> create(
    CollectionScope opened, {
    bool offline = false,
    AppInfo info = editingServer,
    List<SeedTrack> otherTracks = const [],
  }) async {
    final harness = GetInfoCollectionHarness._(
      opened,
      offline: offline,
      info: info,
      otherTracks: otherTracks,
    );
    await harness.start();
    return harness;
  }

  final CollectionScope opened;

  /// The library has these genres, by track.
  Future<void> giveGenres(Map<String, String> genres) async {
    for (final MapEntry(key: uuid, value: genre) in genres.entries) {
      await writeMetadata(uuid, TrackmetadataCompanion(genre: Value(genre)));
    }
  }

  @override
  ProviderListenable<GetInfoCollectionState> get page =>
      getInfoCollectionStateProvider(opened);

  @override
  GetInfoCommands get commands =>
      container.read(getInfoCollectionCommandsProvider(opened));
}

String _describe(GetInfoEditState? state) => state == null
    ? 'nothing'
    : '${state.status}, editing: ${state.isEditing} '
          '${state.edit.values}, saving: ${state.isSaving}, '
          'stored: ${state.stored}, suggestions: ${state.suggestions}, '
          'writes the file: ${state.writesFile}';
