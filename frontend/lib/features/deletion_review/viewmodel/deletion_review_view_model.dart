import 'dart:async';

import 'package:frontend/api/api_exception.dart';
import 'package:frontend/features/deletion_review/viewmodel/deletion_review_commands.dart';
import 'package:frontend/features/deletion_review/viewmodel/deletion_review_state.dart';
import 'package:frontend/features/deletion_review/viewmodel/reviewed_library.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/deletion_review_text.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/track_selection.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/deletion/deletion_preview.dart';
import 'package:frontend/services/deletion/deletion_text.dart';
import 'package:frontend/services/deletion/server_delete_availability.dart';
import 'package:frontend/services/deletion/sync_touch.dart';
import 'package:frontend/services/duplicates/duplicates_delete_rules.dart';
import 'package:riverpod/riverpod.dart';

class DeletionReviewViewModel extends ViewModel<DeletionReviewState>
    implements DeletionReviewCommands {
  DeletionReviewViewModel(this.request);

  final DeletionRequest request;

  late DeleteJobsManager _manager;
  TrackSelection _selection = const TrackSelection.empty();
  bool _isOpen = true;

  /// Without a preview and a reason the server is being asked.
  DeletionPreview? _preview;
  ErrorStatus? _whyNoPreview;

  /// What the server last said of the copy that must remain. It knows of
  /// deletions that this device does not. Null where there is no such copy.
  PreviewedTarget? _otherCopy;

  /// Why the last press handed nothing over, with the preview still there.
  String? _refusal;
  String _typed = '';
  bool _isSending = false;

  /// A sync touched a track of the preview while the deletion was being sent.
  bool _isPreviewOutdated = false;

  /// What the server said of each track in the last preview that had it.
  final _lastKnown = <String, PreviewedTarget>{};

  /// Of the tracks of the request and the copy that must remain.
  late ReviewedLibrary _library;

  /// Only the newest preview counts.
  int _previews = 0;

  @override
  DeletionReviewState build() {
    final manager = _manager = ref.watch(deleteJobsManagerProvider);
    _library = ReviewedLibrary(ref.watch(browseRepositoryProvider));
    manager.jobs.addListener(_show);
    ref
      ..onDispose(() => manager.jobs.removeListener(_show))
      ..listen(trackSyncProvider, (before, now) {
        final wasSyncing = before?.value?.isSyncing ?? false;
        if (now.value case final sync? when wasSyncing && !sync.isSyncing) {
          unawaited(_syncFinished(sync));
        }
      });

    for (final SelectedTrack(:uuid, :baseRevision) in request.tracks) {
      if (_selection.contains(uuid)) continue;
      _selection = _selection.toggled(uuid: uuid, baseRevision: baseRevision);
    }
    _askForPreview();
    return _stateNow();
  }

  @override
  void pressReviewAgain() {
    if (_isOpen && (_whyNoPreview?.canRetry ?? false)) _reviewAnew();
  }

  @override
  void pressRefresh(String id) {
    if (!_isOpen || _isSending) return;
    final revision = _preview?.targets
        .where((it) => it.uuid == id && _offersRefresh(it))
        .firstOrNull
        ?.serverRevision;
    if (revision == null) return;
    _selection = _selection.withRevision(id, revision);
    _reviewAnew();
  }

  @override
  void pressRemove(String id) {
    if (!_isOpen || _isSending || !_selection.contains(id)) return;
    _selection = _selection.without(id);
    if (_selection.isEmpty) return pressCancel();
    _reviewAnew();
  }

  @override
  void typeNumber(String text) {
    if (!_isOpen || _isSending || !_asksForNumber) return;
    _typed = text;
    _show();
  }

  @override
  void pressCancel() {
    if (!_isOpen || _isSending) return;
    _previews++;
    _isOpen = false;
    state = _stateNow();
  }

  @override
  void pressDelete() {
    if (_canDelete) unawaited(_send(_preview!));
  }

  void _show() {
    if (ref.mounted && _isOpen) state = _stateNow();
  }

  void _reviewAnew() {
    _askForPreview();
    _show();
  }

  void _askForPreview() {
    _dropPreview();
    const limit = DeleteJobsManager.maxTargetsPerJob;
    if (_selection.count > limit) {
      _whyNoPreview = ErrorStatus(
        message: tooManyTracksText(limit),
        canRetry: false,
      );
    } else {
      unawaited(_preparePreview(_previews));
    }
  }

  /// [why] is null where another one is asked for.
  void _dropPreview({String? why}) {
    _previews++;
    _preview = null;
    _isPreviewOutdated = false;
    _refusal = null;
    _typed = '';
    _whyNoPreview = why == null
        ? null
        : ErrorStatus(message: why, canRetry: true);
  }

  Future<void> _preparePreview(int number) async {
    bool isAwaited() => ref.mounted && number == _previews;
    try {
      final preview = await _manager.preview([
        for (final SelectedTrack(:uuid, :baseRevision) in _selection.entries)
          DeletionCandidate(uuid, baseRevision),
      ]);
      if (!isAwaited()) return;
      final otherCopy = await _askAboutOtherCopy();
      if (!isAwaited()) return;
      await _readLibrary();
      if (!isAwaited()) return;
      _preview = preview;
      _otherCopy = otherCopy;
      _lastKnown.addAll({for (final it in preview.targets) it.uuid: it});
      _dropIfOutdated();
    } catch (error) {
      if (!isAwaited()) return;
      _dropPreview(why: _messageOf(error));
    }
    _show();
  }

  Future<PreviewedTarget?> _askAboutOtherCopy() async {
    final copy = request.mustRemain;
    if (copy == null) return null;
    final answer = await _manager.preview([
      DeletionCandidate(copy.uuid, copy.baseRevision),
    ]);
    return answer.targets.single;
  }

  static String _messageOf(Object error) => switch (error) {
    DeleteJobsUnavailable(:final reason) => unavailableText(reason),
    ApiException(:final finalRefusalMessage?) => finalRefusalMessage,
    ApiException(:final statusCode, :final errorCode) =>
      deletionPreviewErrorText(statusCode, errorCode),
    FormatException() => unexpectedAnswerText(),
    _ => couldNotReachServerText(),
  };

  Future<void> _readLibrary() => _library.read([
    for (final track in _selection.entries) track.uuid,
    ?request.mustRemain?.uuid,
  ]);

  Future<void> _syncFinished(TrackSyncState sync) async {
    if (!_isOpen) return;
    final isTouched = syncTouched(sync, _selection.entries.map((e) => e.uuid));
    if (isTouched && _isSending) {
      _isPreviewOutdated = true;
    } else if (isTouched && _whyNoPreview == null) {
      _dropPreview(why: libraryChangedText());
      _show();
    }
    await _readLibrary();
    if (!ref.mounted || _isSending) return;
    _dropIfOutdated();
    _show();
  }

  /// Drops a preview that the library, as it was last read, is ahead of, or
  /// that cannot be compared with the copy that must remain.
  void _dropIfOutdated() {
    final preview = _preview;
    if (preview == null) return;
    if (request.mustRemain != null && !_library.isUpToDate) {
      return _dropPreview(why: otherCopyNotReadText);
    }
    final isBehind = preview.targets.any(
      (it) => _library.isAheadOf(it.uuid, it.serverRevision),
    );
    if (_isPreviewOutdated || isBehind) {
      _dropPreview(why: libraryChangedText());
    }
  }

  Future<void> _send(DeletionPreview preview) async {
    final effects = ref.read(effectsCommandsProvider);
    // The sheet may be gone before the deletion is handed over.
    final alive = ref.keepAlive();
    _isSending = true;
    _refusal = null;
    _show();
    try {
      _otherCopy = await _askAboutOtherCopy();
    } catch (error) {
      if (ref.mounted) _dropPreview(why: _messageOf(error));
    }
    if (!ref.mounted) return;
    await _readLibrary();
    if (!ref.mounted) return;
    _dropIfOutdated();
    if (identical(_preview, preview) && _whyBlocked == null) {
      await _handOver(preview, effects);
      if (!ref.mounted) return;
    }
    _isSending = false;
    if (_isOpen) _dropIfOutdated();
    state = _stateNow();
    alive.close();
  }

  Future<void> _handOver(
    DeletionPreview preview,
    EffectsCommands effects,
  ) async {
    try {
      await _manager.submit(preview, confirmedCount: preview.count);
      if (!ref.mounted) return;
      _isOpen = false;
      effects.showToast(
        ToastMessage(
          deletingTracksText(preview.count),
          action: ToastAction(
            .openDeletionHistory,
            onPressed: () => effects.open(const OpenDeletionJobs()),
          ),
        ),
      );
    } on DeletionAwaitingAnswer {
      _refusal = awaitingAnswerText();
    } on DeletionNotConfirmable {
      _dropPreview(why: reviewOutOfDateText());
    } on DeleteJobsUnavailable catch (error) {
      _dropPreview(why: confirmUnavailableText(error.reason));
    } catch (_) {
      _refusal = notSentText();
    }
  }

  bool get _asksForNumber {
    final preview = _preview;
    return preview != null && preview.confirmable && preview.count > 1;
  }

  bool get _canDelete {
    final preview = _preview;
    return _isOpen &&
        !_isSending &&
        preview != null &&
        _whyBlocked == null &&
        (!_asksForNumber || typedCountMatches(_typed, preview.count));
  }

  /// Why the preview cannot be confirmed as things are now.
  String? get _whyBlocked {
    final preview = _preview;
    if (preview == null) return null;
    if (_isPairChanged(preview)) return pairChangedText;
    if (!(_otherCopy?.verdict.hasItsFile ?? true)) return otherCopyNoFileText;
    if (!preview.confirmable) {
      return notConfirmableText(
        needsRefresh: preview.targets.any(
          (it) => it.verdict == .revisionUnknown,
        ),
        offersRefresh: request.mustRemain == null,
      );
    }
    final uuids = preview.targets.map((it) => it.uuid);
    return _manager.awaitingAnswer(uuids) ? awaitingAnswerText() : null;
  }

  /// Whether one of the two copies is no longer as they were compared.
  bool _isPairChanged(DeletionPreview preview) {
    final copy = request.mustRemain;
    if (copy == null) return false;
    return _library[copy.uuid] == null ||
        _library.isAheadOf(copy.uuid, copy.baseRevision) ||
        _mayBeDeleted(copy.uuid) ||
        !(_otherCopy?.verdict.isUntouched ?? false) ||
        preview.targets.any((it) => it.verdict.isOtherThanSelected);
  }

  bool _mayBeDeleted(String uuid) => _manager.jobs.value.values.any(
    (job) =>
        (job.targets.any((it) => it.uuidId == uuid) ||
            job.items.any((it) => it.uuid == uuid)) &&
        !jobFreesCopy(job, uuid),
  );

  bool _offersRefresh(PreviewedTarget target) =>
      request.mustRemain == null && target.refreshed != null;

  DeletionReviewState _stateNow() {
    final typed = _typed.trim();
    return DeletionReviewState(
      isOpen: _isOpen,
      status:
          _whyNoPreview ??
          (_preview == null ? const LoadingStatus() : const ReadyStatus()),
      count: _selection.count,
      tracks: _tracksNow(),
      problem: _isOpen && !_isSending ? _whyBlocked ?? _refusal : null,
      asksForNumber: _asksForNumber,
      typedNumber: _typed,
      isNumberWrong: !'${_selection.count}'.startsWith(typed),
      canDelete: _canDelete,
      isSending: _isSending,
    );
  }

  List<ReviewedTrack> _tracksNow() => switch (_preview) {
    _ when _whyNoPreview != null => const [],
    null => [
      for (final track in _selection.entries)
        if (_lastKnown[track.uuid] case final target?)
          _trackOf(target, isChecked: false),
    ],
    final preview => [
      for (final target in preview.targets) _trackOf(target, isChecked: true),
    ],
  };

  String _titleOf(PreviewedTarget target) =>
      trackTitleOrUnknown(target.title ?? _library[target.uuid]?.title);

  ReviewedTrack _trackOf(PreviewedTarget target, {required bool isChecked}) {
    final track = _library[target.uuid];
    final offersRefresh = isChecked && _offersRefresh(target);
    final title = _titleOf(target);
    final sameTitle = _lastKnown.values.where(
      (it) => _selection.contains(it.uuid) && _titleOf(it) == title,
    );
    return ReviewedTrack(
      id: target.uuid,
      title: title,
      length: durationOfSeconds(track?.duration),
      details: [
        if (sameTitle.length > 1)
          ?joinKnownFacts([target.artist, target.album]),
        ...?request.details[target.uuid],
      ],
      bytes: isChecked ? target.masterSize : null,
      verdict: isChecked
          ? previewVerdictText(target.verdict, offersRefresh: offersRefresh)
          : null,
      isBlocking: isChecked && !target.confirmable,
      offersRefresh: offersRefresh,
    );
  }
}

extension on PreviewVerdict {
  /// Whether the track is no longer the one that was selected.
  bool get isOtherThanSelected => switch (this) {
    .conflict || .alreadyDeleted || .unknownTrack => true,
    .revisionUnknown ||
    .busy ||
    .missingMaster ||
    .fileStatusUnknown ||
    .filePermissionDenied ||
    .ready => false,
  };

  /// Whether the track is as it was selected, with nothing under way on the
  /// server that may change or delete it.
  bool get isUntouched => switch (this) {
    .conflict ||
    .alreadyDeleted ||
    .unknownTrack ||
    .revisionUnknown ||
    .busy => false,
    .missingMaster ||
    .fileStatusUnknown ||
    .filePermissionDenied ||
    .ready => true,
  };

  /// False for a track whose file is missing or cannot be read.
  bool get hasItsFile => switch (this) {
    .missingMaster || .fileStatusUnknown || .filePermissionDenied => false,
    .conflict ||
    .alreadyDeleted ||
    .unknownTrack ||
    .revisionUnknown ||
    .busy ||
    .ready => true,
  };
}

final deletionReviewStateProvider = NotifierProvider.autoDispose
    .family<DeletionReviewViewModel, DeletionReviewState, DeletionRequest>(
      DeletionReviewViewModel.new,
    );

final deletionReviewCommandsProvider = Provider.autoDispose
    .family<DeletionReviewCommands, DeletionRequest>(
      (ref, request) =>
          ref.watch(deletionReviewStateProvider(request).notifier),
    );
