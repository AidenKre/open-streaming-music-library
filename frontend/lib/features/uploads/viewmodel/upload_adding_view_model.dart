import 'dart:async';

import 'package:frontend/features/uploads/viewmodel/upload_adding_state.dart';
import 'package:frontend/features/uploads/viewmodel/uploads_commands.dart';
import 'package:frontend/features/uploads/viewmodel/uploads_notice_view_model.dart';
import 'package:frontend/features/uploads/viewmodel/uploads_reading.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/uploads_notice.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/services/uploads/ignored_files.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_source_picker.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/uploads_notices.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:path/path.dart' as p;
import 'package:riverpod/riverpod.dart';

/// Adding files and folders on the Uploads page.
class UploadAddingViewModel extends ViewModel<UploadAddingState>
    with UploadActions<UploadAddingState>
    implements UploadAddingCommands {
  UploadsOverview? get _overview => ref.read(uploadsReadingProvider).overview;

  /// The add that holds the page; one whose upload is stored goes on without.
  _Add? _add;

  /// What the switch was last set to, until the setting is stored.
  bool? _switched;
  int _switches = 0;

  @override
  UploadAddingState build() {
    keepWhileOpen(ref, const OpenUploads());
    watchNotice();
    ref
      ..watch(uploadsReadingProvider)
      ..watch(_importWithoutReviewProvider);
    return _currentState();
  }

  bool get _importsWithoutReview =>
      _switched ?? ref.read(_importWithoutReviewProvider);

  UploadAddingState _currentState() => UploadAddingState(
    canAdd: _add == null && (_overview?.canAddFiles ?? false),
    offReason: _overview?.unavailableText,
    offersAddFolder: ref.read(capabilitiesProvider).offersAddFolder,
    isAdding: _add != null,
    folderReadText: _add?.readText,
    question: _add?.question,
    importWithoutReview: _importsWithoutReview,
  );

  void _show() {
    if (ref.mounted) state = _currentState();
  }

  @override
  void pressAddFiles() {
    if (state.canAdd) unawaited(_start(_addFiles));
  }

  @override
  void pressAddFolder() {
    if (state.canAdd && state.offersAddFolder) {
      unawaited(_start(_addAnyFolder));
    }
  }

  @override
  void pressChooseFolder(String runId) {
    if (_add == null && _waitsForFolder(runId)) {
      unawaited(_start((add) => _addFolderOf(runId, add)));
    }
  }

  bool _waitsForFolder(String runId) =>
      _overview?.waitsForFolder(runId) ?? false;

  @override
  void pressStopReading() {
    final add = _add;
    if (add?.readText == null) return;
    add!.isStopped = true;
    _release(add);
  }

  @override
  void confirmFolder() => _answer(true);

  @override
  void cancelFolder() => _answer(false);

  void _answer(bool isConfirmed) {
    final add = _add;
    if (add?.question == null) return;
    add!.question = null;
    _show();
    add.answer.complete(isConfirmed);
  }

  @override
  void setImportWithoutReview({required bool isOn}) {
    _switched = isOn;
    _show();
    unawaited(_storeSwitch(isOn));
  }

  /// Not one at a time: a second press takes the first one back.
  Future<void> _storeSwitch(bool isOn) async {
    final number = ++_switches;
    try {
      await ref
          .read(settingsProvider.notifier)
          .set(Setting.importWithoutReview, isOn);
    } catch (error) {
      sayFailure(error);
    }
    if (number == _switches) _switched = null;
    _show();
  }

  /// Runs [action], which holds the page until its upload is stored, it is
  /// stopped, or it ends.
  Future<void> _start(Future<UploadsNotice?> Function(_Add add) action) async {
    final add = _add = _Add();
    _show();
    try {
      sayNotice(await action(add));
    } catch (error) {
      if (!add.isStopped) sayFailure(error);
    } finally {
      _release(add);
    }
  }

  void _release(_Add add) {
    if (!identical(_add, add)) return;
    _add = null;
    _show();
  }

  Future<UploadsNotice?> _addFiles(_Add add) async {
    final picked = await ref.read(uploadSourcePickerProvider).pick();
    if (!ref.mounted) return null;
    final result = picked.sources.isEmpty
        ? null
        : await ref
              .read(uploadManagerProvider)
              .addFiles(picked.sources, onRunStored: () => _release(add));
    return leftOutNotice(
      unreadable: picked.unavailable,
      leftOut: result?.leftOut ?? const [],
    );
  }

  Future<UploadsNotice?> _addAnyFolder(_Add add) async {
    final path = await ref.read(uploadSourcePickerProvider).pickFolder();
    if (path == null || !ref.mounted) return null;
    for (final run in _overview?.runs ?? const <UploadRunSummary>[]) {
      if (!run.offersFolderPick) continue;
      final hasContinued = await _continueRun(run.runId, path, add);
      if (hasContinued != false || add.isStopped || !ref.mounted) return null;
    }
    return _addNewFolder(path, add);
  }

  Future<UploadsNotice?> _addFolderOf(String runId, _Add add) async {
    final path = await ref.read(uploadSourcePickerProvider).pickFolder();
    if (path == null || !ref.mounted) return null;
    final hasContinued = await _continueRun(runId, path, add);
    if (hasContinued != false || add.isStopped || !ref.mounted) return null;
    // Cancelled while the folder was read.
    if (!_waitsForFolder(runId)) return null;
    if (_overview?.canAddFiles != true) throw const UploadsUnavailable();
    return _addNewFolder(path, add, anotherFolderText: anotherFolderText);
  }

  /// Offers the folder at [path] to the upload [runId]; true when it was the
  /// one it waits for. Only Stop ends it: the upload goes on when the page is
  /// closed. Null when the folder could not be read.
  Future<bool?> _continueRun(String runId, String path, _Add add) =>
      _read(path, add, (onProgress) async {
        final ignored = ref.read(ignoredFilesProvider.notifier);
        final walk = await ref
            .read(uploadManagerProvider)
            .continueFolderRun(
              runId,
              path,
              stopped: () => add.isStopped,
              onProgress: onProgress,
            );
        if (walk == null) return false;
        if (walk.audioFiles.isEmpty) {
          sayNotice(noReadableAudioNotice(p.basename(path), walk));
        } else {
          ignored.remember(runId, walk.otherFiles);
          sayNotice(unreadableNotice(walk));
        }
        return true;
      });

  Future<UploadsNotice?> _addNewFolder(
    String path,
    _Add add, {
    String? anotherFolderText,
  }) async {
    final manager = ref.read(uploadManagerProvider);
    final name = p.basename(path);
    final walk = await _read(
      path,
      add,
      (onProgress) => manager.walkFolder(
        path,
        stopped: () => add.isStopped || !ref.mounted,
        onProgress: onProgress,
      ),
    );
    if (walk == null || add.isStopped || !ref.mounted) return null;
    if (walk.audioFiles.isEmpty) return noReadableAudioNotice(name, walk);
    add.question = FolderQuestion(
      foundText: folderFoundText(name, walk),
      leftOutLines: [
        for (final kind in FolderLeftOut.values)
          if (kind.textOf(walk) case final text?)
            (text: text, isProblem: kind.isProblem),
      ],
      anotherFolderText: anotherFolderText,
    );
    _show();
    if (!await add.answer.future || !ref.mounted) return null;
    // The upload goes on when the page is closed.
    final ignored = ref.read(ignoredFilesProvider.notifier);
    final result = await manager.addFolder(
      path,
      walk,
      autoImport: _importsWithoutReview,
      onRunStored: (runId) {
        ignored.remember(runId, walk.otherFiles);
        _release(add);
      },
    );
    return leftOutNotice(leftOut: result.leftOut);
  }

  /// Says that the folder at [path] is read while [read] runs. Null, and said,
  /// when it could not be read.
  Future<T?> _read<T>(
    String path,
    _Add add,
    Future<T> Function(void Function(int found) onProgress) read,
  ) async {
    final name = p.basename(path);
    void tell(int? found) {
      add.readText = folderReadText(name, found: found);
      _show();
    }

    tell(null);
    try {
      return await read(tell);
    } on UploadSourceUnavailable {
      if (!add.isStopped && ref.mounted) {
        sayNotice(UploadsNotice(folderUnreadableText(name)));
      }
      return null;
    } finally {
      add.readText = null;
      _show();
    }
  }
}

/// One press of Add files, Add folder or Choose folder.
class _Add {
  bool isStopped = false;

  /// The line while its folder is read.
  String? readText;
  FolderQuestion? question;
  final answer = Completer<bool>();
}

final _importWithoutReviewProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(settingsProvider).get(Setting.importWithoutReview),
);

final uploadAddingStateProvider =
    NotifierProvider.autoDispose<UploadAddingViewModel, UploadAddingState>(
      UploadAddingViewModel.new,
    );

final uploadAddingCommandsProvider = Provider.autoDispose<UploadAddingCommands>(
  (ref) => ref.watch(uploadAddingStateProvider.notifier),
);
