import 'dart:async';

import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:riverpod/misc.dart' show Override;
import 'package:riverpod/riverpod.dart';

import '../../helpers/edit_outbox_harness.dart' show outboxLibrary;
import '../../helpers/edit_server.dart';
import '../../helpers/library_harness.dart';
import '../../helpers/library_seed.dart';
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

/// The Get info page of the track 'a' of [outboxLibrary], 'Noon' by The Band,
/// with the product's own edit outbox and an [EditServer].
class GetInfoHarness extends LibraryHarness {
  GetInfoHarness._({required super.offline, required FutureOr<AppInfo>? info})
    : _info = info;

  /// Not listened to yet. [info] is what the server says can be done; with null
  /// the app asks for it by itself.
  static Future<GetInfoHarness> create({
    bool offline = false,
    FutureOr<AppInfo>? info = editingServer,
  }) async {
    final harness = GetInfoHarness._(offline: offline, info: info);
    await harness.start();
    harness.opened = await harness.track('a');
    return harness;
  }

  final FutureOr<AppInfo>? _info;
  final server = EditServer();
  late final reads = SteeredReads(db);
  late final TrackScope opened;
  ProviderSubscription<GetInfoState>? _page;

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
    await seedLibrary(db, outboxLibrary);
  }

  GetInfoState get state => container.read(getInfoStateProvider(opened));

  GetInfoCommands get commands =>
      container.read(getInfoCommandsProvider(opened));

  /// Listens to the page, as its view does until [leave], and waits until it
  /// is ready.
  Future<GetInfoState> open() {
    _page = container.listen(getInfoStateProvider(opened), (_, _) {});
    return shows((state) => state.status == const ReadyStatus());
  }

  void leave() => _page!.close();

  /// The first state of the page that [matches].
  Future<GetInfoState> shows(bool Function(GetInfoState state) matches) =>
      firstState(getInfoStateProvider(opened), matches, describe: _describe);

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

  /// The messages shown so far.
  List<String> get messages => [
    for (final queued in container.read(effectsQueueProvider))
      if (queued.effect case ToastEffect(:final toast)) toast.message,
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

  /// Another device gives the track [title], and a sync brings that.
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

  /// Whether this device cannot store an edit, as on a full disk.
  Future<void> setStorageFull({required bool isFull}) => db.customStatement(
    isFull
        ? 'CREATE TRIGGER full_disk BEFORE INSERT ON pending_edits '
              "BEGIN SELECT RAISE(ABORT, 'disk full'); END"
        : 'DROP TRIGGER full_disk',
  );
}

String _describe(GetInfoState? state) => state == null
    ? 'nothing'
    : '${state.status}, ${state.title}, editing: ${state.isEditing} '
          '${state.edit.values}, saving: ${state.isSaving}, '
          'stored: ${state.stored}, suggestions: ${state.suggestions}, '
          'writes the file: ${state.writesFile}';
