import 'dart:async';

import 'package:frontend/features/uploads/viewmodel/upload_row_buttons.dart';
import 'package:frontend/features/uploads/viewmodel/upload_rows.dart';
import 'package:frontend/features/uploads/viewmodel/upload_storage.dart';
import 'package:frontend/features/uploads/viewmodel/uploads_commands.dart';
import 'package:frontend/features/uploads/viewmodel/uploads_notice_view_model.dart';
import 'package:frontend/features/uploads/viewmodel/uploads_reading.dart';
import 'package:frontend/features/uploads/viewmodel/uploads_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/upload_list_text.dart';
import 'package:frontend/models/uploads_notice.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/file_location.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_source_picker.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/upload_storage_use.dart';
import 'package:frontend/services/uploads/uploads_notices.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:frontend/services/uploads/uploads_visibility.dart';
import 'package:riverpod/riverpod.dart';

/// The list of the Uploads page, and the actions of its rows.
class UploadsViewModel extends ViewModel<UploadsState>
    with UploadActions<UploadsState>
    implements UploadsCommands {
  UploadFilter _filter = UploadFilter.all;
  bool _isPicking = false;

  @override
  UploadsState build() {
    keepWhileOpen(ref, const OpenUploads());
    watchNotice();
    ref.watch(_usageReadWhenShownProvider);
    ref.watch(uploadsReadingProvider);
    return _currentState();
  }

  UploadsReading get _reading => ref.read(uploadsReadingProvider);

  UploadsState _currentState() {
    final counts = _reading.counts.value;
    final isRead = counts != null && _reading.overview != null;
    int count(UploadFilter filter) =>
        UploadIntentStore.countUnder(counts!, filter);
    // A chip chosen before must not hide files that are added later.
    if (isRead && count(UploadFilter.all) == 0) _filter = UploadFilter.all;
    final rowCount = isRead ? count(_filter) : null;
    return UploadsState(
      status: switch (rowCount) {
        null when _reading.isUnreadable => const ErrorStatus(
          message: uploadsUnreadableText,
          canRetry: true,
        ),
        null => const LoadingStatus(),
        // An upload without a row, being prepared or refused as a whole, is
        // an upload all the same.
        0 when _filter == UploadFilter.all && _hasUploadWithoutRows =>
          const ReadyStatus(),
        0 => EmptyStatus(message: noUploadsText(_filter)),
        _ => const ReadyStatus(),
      },
      filter: _filter,
      chips: [
        if (isRead)
          for (final filter in UploadFilter.values)
            if (count(filter) case final n
                when n > 0 || filter == UploadFilter.all || filter == _filter)
              UploadChip(filter, count: n, isChosen: filter == _filter),
      ],
      rowCount: rowCount,
      isUploading: isUploadingIn(_reading),
      checkLines: [
        ?waitingToCheckText(_reading.usage),
        ?serverBusyText(_reading.usage),
      ],
      offReason: _reading.overview?.actionsOffText,
      storage: uploadStorageOf(_reading.usage),
    );
  }

  bool get _hasUploadWithoutRows {
    final overview = _reading.overview!;
    return overview.runs.isNotEmpty || overview.otherBatches.isNotEmpty;
  }

  @override
  void chooseFilter(UploadFilter filter) {
    _filter = filter;
    state = _currentState();
  }

  @override
  void pressTryAgain() => ref
    ..invalidate(uploadStateCountsProvider)
    ..invalidate(uploadRunCountsProvider)
    ..invalidate(uploadRowsPageProvider);

  @override
  void pressRowAction(String id, UploadRowAction action) {
    final overview = _reading.overview;
    if (overview == null) return;
    final find = ref.read(findUploadProvider);
    final hasFileManager = ref.read(capabilitiesProvider).fileManager != null;
    final act = _actionOf(action);
    unawaited(
      run((id, action), () async {
        final upload = await find(id);
        final isOffered =
            upload != null &&
            uploadRowButtons(
              upload,
              overview,
              hasFileManager: hasFileManager,
            ).contains(UploadRowButton(action, isOn: true));
        return isOffered ? act(upload) : null;
      }),
    );
  }

  /// What [action] does to an upload that offers it. The page can close before
  /// it is called: what is only sent to the model is sent all the same, and
  /// what the page would show is not shown.
  Future<UploadsNotice?> Function(UploadIntentRecord upload) _actionOf(
    UploadRowAction action,
  ) {
    final manager = ref.read(uploadManagerProvider);
    return switch (action) {
      UploadRowAction.cancel => (upload) async {
        await manager.cancel(upload.itemUuid);
        return null;
      },
      UploadRowAction.dismiss => (upload) async {
        await manager.dismiss(upload.itemUuid);
        return null;
      },
      UploadRowAction.retry => (upload) async => _noticeOf(
        retryOutcomeText(await manager.retry(upload.itemUuid)),
      ),
      UploadRowAction.reviewTags => (upload) async => _open(
        OpenUploadReview(batchUuid: upload.batchUuid, startAt: upload.itemUuid),
      ),
      UploadRowAction.showFiles => (upload) async => _open(
        OpenUploadChildren(
          batchUuid: upload.batchUuid,
          itemUuid: upload.itemUuid,
        ),
      ),
      UploadRowAction.showFile => _showFile,
      UploadRowAction.reselectFile => (upload) => _sendPicked(
        (file) => manager.reselect(upload.itemUuid, file),
      ),
      UploadRowAction.uploadAnyway => (upload) => _uploadAnyway(
        manager,
        upload.itemUuid,
      ),
    };
  }

  static UploadsNotice? _noticeOf(String? text) =>
      text == null ? null : UploadsNotice(text);

  UploadsNotice? _open(Destination destination) {
    if (ref.mounted) ref.read(effectsCommandsProvider).open(destination);
    return null;
  }

  Future<UploadsNotice?> _showFile(UploadIntentRecord upload) async {
    if (!ref.mounted) return null;
    final answer = await ref
        .read(fileLocationProvider)
        .show(upload.sourcePath!);
    return answer == ShowFileAnswer.notOpened
        ? UploadsNotice(folderNotOpenedText)
        : null;
  }

  Future<UploadsNotice?> _uploadAnyway(
    UploadManager manager,
    String itemUuid,
  ) async {
    final outcome = await manager.uploadAnyway(itemUuid);
    return switch (outcome) {
      ReselectOutcome.unreadable ||
      ReselectOutcome.differentFile => await _sendPicked(
        (file) => manager.uploadAnyway(itemUuid, picked: file),
      ),
      _ => _noticeOf(reselectOutcomeText(outcome)),
    };
  }

  /// Has the person pick a file, and gives it to [send].
  Future<UploadsNotice?> _sendPicked(
    Future<ReselectOutcome> Function(FileUploadSource file) send,
  ) async {
    if (_isPicking || !ref.mounted) return null;
    _isPicking = true;
    final UploadSelection picked;
    try {
      picked = await ref.read(uploadSourcePickerProvider).pickOne();
    } finally {
      _isPicking = false;
    }
    if (picked.isEmpty || !ref.mounted) return null;
    final file = picked.sources.firstOrNull;
    return _noticeOf(
      reselectOutcomeText(
        file == null ? ReselectOutcome.unreadable : await send(file),
      ),
    );
  }
}

/// Reads the storage use each time the page comes on screen. A provider of its
/// own, so that a new build of the view model does not read it.
final _usageReadWhenShownProvider = Provider.autoDispose<void>((ref) {
  final visible = ref.watch(uploadsVisibilityProvider).visible;
  final usage = ref.watch(uploadUsageProvider.notifier);
  void read() {
    if (visible.value) unawaited(usage.refresh());
  }

  visible.addListener(read);
  ref.onDispose(() => visible.removeListener(read));
  read();
});

final uploadsStateProvider =
    NotifierProvider.autoDispose<UploadsViewModel, UploadsState>(
      UploadsViewModel.new,
    );

final uploadsCommandsProvider = Provider.autoDispose<UploadsCommands>(
  (ref) => ref.watch(uploadsStateProvider.notifier),
);
