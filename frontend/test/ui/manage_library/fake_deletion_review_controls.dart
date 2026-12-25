import 'package:flutter/foundation.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';
import 'package:frontend/services/deletion/deletion_preview.dart';
import 'package:frontend/ui/manage_library/deletion_review_controller.dart';

/// A [DeletionReviewControls] for widget tests: settable state, every input
/// recorded in [calls] (`requestPreview`, `refreshTarget <uuid>`,
/// `removeTarget <uuid>`, `confirm <count>`, `dispose`).
class FakeDeletionReviewControls extends ChangeNotifier
    implements DeletionReviewControls {
  @override
  ReviewStage stage = ReviewStage.idle;
  @override
  DeletionPreview? preview;
  @override
  String? message;
  @override
  String? blockedReason;
  @override
  bool canConfirm = true;
  @override
  String? submittedOperation;
  @override
  bool nothingToReview = false;

  final calls = <String>[];

  /// The preview object the last [confirm] was given.
  DeletionPreview? confirmedShown;
  int? confirmedCount;

  /// What [confirm] answers; [messageAfterConfirm] is set as [message] first.
  bool confirmResult = true;
  String? messageAfterConfirm;
  bool _disposed = false;

  void notify() => notifyListeners();

  @override
  Future<void> requestPreview() async => calls.add('requestPreview');

  @override
  Future<void> refreshTarget(String uuid) async =>
      calls.add('refreshTarget $uuid');

  @override
  Future<void> removeTarget(String uuid) async =>
      calls.add('removeTarget $uuid');

  @override
  Future<bool> confirm(
    DeletionPreview shown, {
    required int confirmedCount,
  }) async {
    calls.add('confirm $confirmedCount');
    confirmedShown = shown;
    this.confirmedCount = confirmedCount;
    if (!confirmResult) {
      message = messageAfterConfirm;
      notifyListeners();
    }
    return confirmResult;
  }

  @override
  void dispose() {
    calls.add('dispose');
    if (_disposed) return;
    _disposed = true;
    super.dispose();
  }
}

/// A deletion jobs manager that has no job: only its job map is real (one
/// notifier per fake, so one per case), every other member fails fast
/// through [noSuchMethod]. [dispose] closes the notifier; dispose the
/// controller and the container that read it first.
class NoDeleteJobs implements DeleteJobsManager {
  @override
  final ValueNotifier<Map<String, DeleteJob>> jobs = ValueNotifier(const {});

  void dispose() => jobs.dispose();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
