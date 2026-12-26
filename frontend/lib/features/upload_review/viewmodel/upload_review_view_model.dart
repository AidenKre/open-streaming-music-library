import 'dart:async';

import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/upload_review/viewmodel/build_upload_review_state.dart';
import 'package:frontend/features/upload_review/viewmodel/review_edits.dart';
import 'package:frontend/features/upload_review/viewmodel/review_files.dart';
import 'package:frontend/features/upload_review/viewmodel/review_picture.dart';
import 'package:frontend/features/upload_review/viewmodel/review_reader.dart';
import 'package:frontend/features/upload_review/viewmodel/upload_review_commands.dart';
import 'package:frontend/features/upload_review/viewmodel/upload_review_reading.dart';
import 'package:frontend/features/upload_review/viewmodel/upload_review_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/page_arrivals.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/upload_duplicate_banners.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/models/upload_review_text.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/field_suggester.dart';
import 'package:frontend/services/library_refresh.dart';
import 'package:frontend/services/operations/durable_submission.dart'
    show SubmissionConflict;
import 'package:frontend/services/session_service.dart';
import 'package:frontend/services/uploads/upload_review.dart';
import 'package:frontend/services/uploads/upload_review_rules.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/upload_types.dart'
    show UploadIntentMissing;
import 'package:riverpod/riverpod.dart';

/// The review of an upload, one file at a time. It lives as long as its page is
/// open on some tab.
class UploadReviewViewModel extends ViewModel<UploadReviewState>
    implements UploadReviewCommands {
  UploadReviewViewModel(this.opened);

  /// The page as it was opened.
  final OpenUploadReview opened;

  late ReviewFiles _files;
  late ReviewEdits _edits;
  late ReviewReader _reader;
  late ReviewPicture _picture;
  late UploadReviewReading _reading;
  late final _refresh = LibraryRefresh(
    () => ref,
    onEnd: ([_]) => unawaited(_readAll(isAskedFor: true)),
  );

  /// Null without a file.
  ReviewItemView? _view;
  bool _writesTags = false;
  bool _isSending = false;
  String? _notice;

  /// Rises with every move, so that one can tell whether a later one began.
  int _moves = 0;
  ({String itemUuid, String text})? _outcome;

  EffectsCommands get _effects => ref.read(effectsCommandsProvider);
  UploadReview get _review => ref.read(uploadReviewProvider);
  PreviewCommands get _preview => ref.read(previewCommandsProvider);
  FieldSuggester get _suggester =>
      ref.read(fieldSuggesterProvider(opened).notifier);

  /// What it watches never changes, so it is built once.
  @override
  UploadReviewState build() {
    _files = ReviewFiles(opened);
    _edits = ref.watch(reviewEditsProvider);
    _reader = ReviewReader(
      ref,
      _files,
      _edits,
      onOtherFile: _onOtherFile,
      onChange: _onChange,
      onRead: _show,
    );
    _picture = ReviewPicture(ref, onLoaded: _show);
    keepWhileOpen(ref, opened);
    endPreviewOnLeaving(ref, opened, () => _preview.closeOwn(state.previews));
    listenForArrivals(ref, opened, () => unawaited(_readAll()));
    ref.listen(uploadReviewReadingProvider(opened), (_, reading) {
      final wasBlocked = _reading.blocked != ServerBlockedReason.none;
      if (wasBlocked && reading.blocked == ServerBlockedReason.none) {
        _reader.failure = _reader.failure?.afterBlock();
      }
      _reading = reading;
      _show();
    });
    _reading = ref.read(uploadReviewReadingProvider(opened));
    scheduleMicrotask(() {
      if (ref.mounted) unawaited(_readAll());
    });
    return _currentState();
  }

  UploadReviewState _currentState() {
    final file = _files.current;
    final edit = _edits.of(file?.itemUuid);
    _reader.watchTracksOf([file?.itemUuid, _outcome?.itemUuid]);
    _view = reviewItemViewOf(
      _files,
      _reading.overview,
      chosenFor: _review.chosenDuplicates,
      nowUtcMs: ref.read(clockProvider).nowUtcMs(),
      hasEdit: edit.isNotEmpty || _edits.isUnread(file?.itemUuid),
    );
    return buildUploadReviewState(_reading, _files, _view, (
      failure: _reader.failure?.statusFor(_reading.blocked),
      edit: edit,
      picture: _picture.shown,
      writesTags: _writesTags,
      isSending: _isSending,
      trackOf: _reader.trackOf,
      outcome: _outcome,
      notice: _notice,
    ));
  }

  void _show() {
    if (!ref.mounted) return;
    state = _currentState();
    _picture.show(_view);
  }

  void _say(String? notice) {
    _notice = notice;
    _show();
  }

  /// As [_say] about [file], which is named unless it is on screen.
  void _sayOf(UploadItem file, String? text) {
    if (file.itemUuid == _files.current?.itemUuid) return _say(text);
    if (text != null) _say('${file.filename}: $text');
  }

  /// Once the files were read, a failure is told only when the user asked for
  /// them.
  Future<void> _readAll({bool isAskedFor = false}) async {
    final failure = await _reader.readAll(_reading.overview);
    if (failure != null && isAskedFor) _say(failure);
  }

  void _onChange(FileChange change) {
    final (:itemUuid, :before, :after) = change;
    if (itemUuid != _files.current?.itemUuid ||
        !reviewAdvances(before: before, after: after)) {
      return;
    }
    _outcome = (
      itemUuid: itemUuid,
      text: reviewOutcomeText(
        _files[itemUuid]!.filename,
        isInLibrary: after == UploadItemState.duplicate,
      ),
    );
    _show();
    _move(1);
  }

  void _move(int step) {
    final uuid = _files.neighbour(step);
    if (uuid != null) unawaited(_goTo(uuid));
  }

  /// The file on screen stays until the edits of [uuid] are read. The server is
  /// not waited for.
  Future<void> _goTo(String uuid) async {
    final move = ++_moves;
    // A preview that still loads must not begin to sound meanwhile.
    _preview.closeOwn(state.previews);
    unawaited(_reader.readFile(uuid));
    await _edits.load(uuid);
    if (!ref.mounted || move != _moves || !_files.goTo(uuid)) return;
    _onOtherFile();
    _show();
  }

  void _onOtherFile({bool isFirst = false}) {
    final startAt = opened.startAt;
    final uuid = _files.current?.itemUuid;
    if (_edits.isUnread(uuid)) {
      _notice = editsNotLoadedText;
    } else if (isFirst && startAt != null && uuid != startAt) {
      _notice = startFileGoneText;
    }
    _preview.closeOwn(state.previews);
    _suggester.stop();
    _writesTags = false;
    _picture.drop();
  }

  bool _isOnScreen(ShownFile shown) => state.file?.shown == shown;

  /// Whether [shown] can be imported now; the user is told when it cannot.
  bool _canImport(ShownFile shown, {required bool isOffered}) {
    if (_isSending) return false;
    if (_isOnScreen(shown) && isOffered) return true;
    final offText = _reading.overview?.actionsOffText;
    final isOff = _isOnScreen(shown) && offText != null;
    _say(isOff ? notImportedText(offText) : reviewedFileChangedText);
    return false;
  }

  /// [action] on [file], after which the notice says what went wrong.
  Future<void> _act(
    UploadItem file,
    Future<String?> Function(UploadReview review) action,
  ) async {
    _say(null);
    try {
      _sayOf(file, await action(_review));
    } on SubmissionConflict {
      _sayOf(file, alreadyImportingText);
    } on UploadIntentMissing {
      if (!ref.mounted) return;
      await _readAll();
      _sayOf(file, reviewItemNotHereText);
    } catch (error) {
      _sayOf(file, reviewActionFailedText(error));
      if (ref.mounted) unawaited(_reader.readFile(file.itemUuid));
    }
  }

  /// As [_act], with the buttons of the file off until it has ended.
  Future<void> _send(
    Future<String?> Function(UploadReview review, UploadItem file) action,
  ) async {
    final file = _files.current!;
    _isSending = true;
    _suggester.stop();
    await _act(file, (review) => action(review, file));
    _isSending = false;
    _show();
  }

  void _sendBack() => unawaited(
    _send((review, file) async {
      final outcome = await review.backToReview(file.itemUuid);
      if (ref.mounted) unawaited(_reader.readFile(file.itemUuid));
      return retryOutcomeText(outcome);
    }),
  );

  void _import({required MetadataEdit? edit}) {
    final writesTags = state.tagWriting.isOn;
    unawaited(
      _send((review, file) async {
        await (edit == null
            ? review.skip(file)
            : review.confirm(file, edit, writeTags: writesTags));
        return null;
      }),
    );
  }

  @override
  void pressNext() => _pressMove(1);

  @override
  void pressPrevious() => _pressMove(-1);

  void _pressMove(int step) {
    if (_notice != null) _say(null);
    _move(step);
  }

  @override
  void changeTag(String key, Object? value) {
    final file = state.file;
    if (file == null || !file.isEditable) return;
    _edits.set(
      file.shown.itemUuid,
      state.edit.set(key, value).changesFrom(state.stored),
    );
    _suggester.typed(key, value?.toString() ?? '');
    _show();
  }

  @override
  void setWritesTags({required bool writesTags}) {
    if (!state.tagWriting.canChange) return;
    _writesTags = writesTags;
    _show();
  }

  @override
  void pressConfirm(ShownFile shown) {
    if (_canImport(shown, isOffered: state.file?.canConfirm ?? false)) {
      _import(edit: state.edit);
    }
  }

  @override
  void pressSkip(ShownFile shown) {
    if (_canImport(shown, isOffered: state.file?.canSkip ?? false)) {
      _import(edit: null);
    }
  }

  @override
  void pressCancelFile(ShownFile shown) {
    if (!_isOnScreen(shown) || !state.file!.canCancel) return;
    // It is kept on this device first and can wait long for the server, so the
    // other buttons stay on.
    unawaited(
      _act(_files.current!, (review) async {
        await review.cancel(shown.itemUuid);
        if (ref.mounted) _edits.drop(shown.itemUuid);
        return null;
      }),
    );
  }

  @override
  void pressTryAgainFile(ShownFile shown) {
    if (!_isOnScreen(shown) || !state.file!.offersTryAgain) return;
    switch (_view!.tryAgain!) {
      case ReviewTryAgain.importAsIs:
        _import(edit: null);
      case ReviewTryAgain.sendAgain:
        _sendBack();
    }
  }

  /// Imports [shown] although [group] has the same audio.
  void importBeside(ShownFile shown, DuplicateGroup group) {
    if (!_isOnScreen(shown) || !state.file!.canDecideDuplicates) return;
    _review.chooseDuplicates(_files.current!, group);
    _show();
  }

  /// Closes [shown] with the library's track [trackUuid].
  void useTrack(ShownFile shown, String? trackUuid) {
    if (!_isOnScreen(shown) || trackUuid == null || _isSending) return;
    unawaited(
      _send((review, file) async {
        await review.resolveDuplicate(file, trackUuid);
        return null;
      }),
    );
  }

  void sendBackToReview(ShownFile shown) {
    if (_isOnScreen(shown) && state.file!.canGoBackToReview) _sendBack();
  }

  @override
  void pressTryAgain() {
    if (state.status case ErrorStatus(canRetry: true)) unawaited(_readAll());
  }

  @override
  Future<void> pressRefresh() async {
    if (state.canRefresh) await _refresh.press();
  }

  @override
  void pressShowNewFiles() => unawaited(_readAll(isAskedFor: true));

  @override
  void pressPreview() {
    if (!state.preview.isOn) return;
    togglePreview(
      _preview,
      _reading.preview,
      StagedUploadPreview(state.file!.shown.itemUuid),
    );
  }

  @override
  void pressViewTrack(String trackUuid) {
    final track = _reader.watchedTrack(trackUuid);
    if (track != null) _effects.open(OpenGetInfo(TrackScope(track)));
  }

  @override
  void pressSettings() => _effects.open(const OpenSettings());

  @override
  void dismissNotice() => _say(null);
}

final uploadReviewStateProvider = NotifierProvider.autoDispose
    .family<UploadReviewViewModel, UploadReviewState, OpenUploadReview>(
      UploadReviewViewModel.new,
    );

final uploadReviewCommandsProvider = Provider.autoDispose
    .family<UploadReviewCommands, OpenUploadReview>(
      (ref, opened) => ref.watch(uploadReviewStateProvider(opened).notifier),
    );
