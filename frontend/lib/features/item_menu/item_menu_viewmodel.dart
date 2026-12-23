import 'dart:async';

import 'package:frontend/features/item_menu/viewmodel/item_actions.dart';
import 'package:frontend/features/item_menu/viewmodel/item_menu_reading.dart';
import 'package:frontend/features/item_menu/viewmodel/item_menu_state.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/conversion/conversion_service.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:riverpod/misc.dart' show KeepAliveLink;
import 'package:riverpod/riverpod.dart';

export 'package:frontend/features/item_menu/viewmodel/item_actions.dart';
export 'package:frontend/features/item_menu/viewmodel/item_menu_state.dart';

abstract interface class ItemMenuCommands {
  /// Closes the menu and runs its action of this [kind]. Does nothing when the
  /// menu is closed, or when that action is off or no longer offered. Delete
  /// download first asks, through the active prompt.
  void pressAction(ItemActionKind kind);

  void pressDismiss();

  /// The two answers to the question of Delete download. Each does nothing
  /// when no question is open.
  void confirmDeleteDownload();
  void cancelDeleteDownload();
}

/// The menu of one item. It outlives the menu while its question is open.
class ItemMenuViewModel extends ViewModel<ItemMenuState>
    implements ItemMenuCommands {
  ItemMenuViewModel(this.subject);

  final ItemMenuSubject subject;

  late final _runner = LibraryActionRunner(() => ref, onBusy: (_) {});
  late ItemMenuReading _item;
  bool _isOpen = true;

  /// The question that waits for its answer, and what keeps this view model
  /// alive until then.
  ConfirmPrompt? _question;
  KeepAliveLink? _untilAnswered;

  @override
  ItemMenuState build() {
    // A link holds only until the next build.
    if (_question != null) _untilAnswered = ref.keepAlive();
    _item = watchItemMenuReading(ref, subject.scope);
    if (_item.isGone) _isOpen = false;
    return ItemMenuState(
      head: _item.head,
      actions: buildRowActions(subject, _item.facts),
      isAnchored: ref.watch(capabilitiesProvider).anchorsMenus,
      isOpen: _isOpen,
    );
  }

  @override
  void pressAction(ItemActionKind kind) {
    final ItemMenuState(:isOpen, :actions) = state;
    if (!isOpen || !actions.any((a) => a.kind == kind && !a.isOff)) return;
    _close();
    _perform(kind, _item.scope);
  }

  @override
  void pressDismiss() => _close();

  @override
  void confirmDeleteDownload() {
    if (_question case final question?) {
      ref.read(promptCommandsProvider).confirm(question);
    }
  }

  @override
  void cancelDeleteDownload() {
    if (_question case final question?) {
      ref.read(promptCommandsProvider).cancel(question);
    }
  }

  void _close() {
    _isOpen = false;
    state = ItemMenuState(
      head: state.head,
      actions: state.actions,
      isAnchored: state.isAnchored,
      isOpen: false,
    );
  }

  void _perform(ItemActionKind kind, LibraryScope scope) {
    switch (kind) {
      case ItemActionKind.play:
        _play(scope);
      case ItemActionKind.shuffle:
        _start((actions) => actions.shuffle(scope));
      case ItemActionKind.playNext:
        _start((actions) => actions.playNext(scope));
      case ItemActionKind.addToQueue:
        _start((actions) => actions.addToQueue(scope));
      case ItemActionKind.goToAlbum:
        if (scope.album case final album?) _goTo(OpenAlbum(album));
      case ItemActionKind.goToArtist:
        if (scope.artist case final artist?) _goTo(OpenArtist(artist));
      case ItemActionKind.download:
        unawaited(_download(scope, failure: downloadFailedMessage(scope)));
      case ItemActionKind.downloadAgain:
        unawaited(_download(scope, failure: redownloadFailedMessage));
      case ItemActionKind.deleteDownload:
        _askToDelete(scope);
      case ItemActionKind.deleteDamagedFile:
        _delete(scope);
      case ItemActionKind.getInfo:
        _goTo(OpenGetInfo(scope));
      case ItemActionKind.convert:
        _goTo(OpenConvert(scope));
      case ItemActionKind.cancelConversion:
        unawaited(_cancelConversion());
      case ItemActionKind.removeFromQueue:
        _removeFromQueue();
    }
  }

  void _goTo(Destination page) => ref.read(effectsCommandsProvider).open(page);

  void _start(
    Future<PlaybackOutcome> Function(LibraryActionControls actions) action,
  ) => unawaited(_runner.run(action));

  void _play(LibraryScope scope) {
    switch (subject) {
      case LibraryItemSubject():
        _start((actions) => actions.play(scope));
      case QueueEntrySubject(:final entryId):
        final sessionId = ref.read(queuePlayerProvider).queue.sessionId;
        final player = ref.read(queuePlayerProvider.notifier);
        _start((_) async {
          await player.skipToTrack(entryId);
          // Without a session the entry went with its queue, and the player
          // did nothing.
          return sessionId == null ? const Superseded() : Accepted(sessionId);
        });
    }
  }

  void _removeFromQueue() {
    if (subject case QueueEntrySubject(:final entryId)) {
      final player = ref.read(queuePlayerProvider.notifier);
      unawaited(
        _runner.runDownloadAction(
          (_) => player.removeFromQueue(entryId),
          failure: removeFromQueueFailedMessage,
        ),
      );
    }
  }

  Future<void> _download(LibraryScope scope, {required String failure}) async {
    final effects = ref.read(effectsCommandsProvider);
    final isQueued = await _runner.runDownloadAction(
      (actions) => actions.download(scope),
      failure: failure,
    );
    if (isQueued) effects.showToast(ToastMessage(downloadQueuedMessage(scope)));
  }

  Future<void> _cancelConversion() async {
    final job = _item.facts.conversion;
    if (job == null) return;
    final effects = ref.read(effectsCommandsProvider);
    final failure = await ref.read(conversionServiceProvider).cancel(job.jobId);
    if (failure != null) effects.showToast(ToastMessage(failure));
  }

  void _askToDelete(LibraryScope scope) {
    final count = _item.facts.downloadedCount;
    if (count == null) return;
    final question = deleteDownloadsPrompt(
      count,
      onConfirm: () {
        _delete(scope);
        _endQuestion();
      },
      onCancel: _endQuestion,
    );
    _question = question;
    _untilAnswered = ref.keepAlive();
    ref.read(promptCommandsProvider).publish(question);
  }

  void _endQuestion() {
    _question = null;
    _untilAnswered?.close();
    _untilAnswered = null;
  }

  void _delete(LibraryScope scope) => unawaited(
    _runner.runDownloadAction(
      (actions) => actions.deleteDownloads(scope),
      failure: deleteDownloadsFailedMessage(scope),
    ),
  );
}

final itemMenuProvider = NotifierProvider.autoDispose
    .family<ItemMenuViewModel, ItemMenuState, ItemMenuSubject>(
      ItemMenuViewModel.new,
    );

final itemMenuCommandsProvider = Provider.autoDispose
    .family<ItemMenuCommands, ItemMenuSubject>(
      (ref, subject) => ref.watch(itemMenuProvider(subject).notifier),
    );
