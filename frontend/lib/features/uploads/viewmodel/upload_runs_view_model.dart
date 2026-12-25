import 'package:frontend/features/uploads/viewmodel/upload_runs_state.dart';
import 'package:frontend/features/uploads/viewmodel/uploads_commands.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

class UploadRunsViewModel extends ViewModel<UploadRunsState>
    implements UploadRunsCommands {
  @override
  UploadRunsState build() => throw UnimplementedError();

  @override
  void pressReviewRun(String runId) => throw UnimplementedError();

  @override
  void pressReviewBatch(String batchUuid) => throw UnimplementedError();

  @override
  void pressRetryRunImports(String runId) => throw UnimplementedError();

  @override
  void pressRetryBatchImports(String batchUuid) => throw UnimplementedError();

  @override
  void pressCancelRun(String runId) => throw UnimplementedError();

  @override
  void confirmCancelRun() => throw UnimplementedError();

  @override
  void closeCancelQuestion() => throw UnimplementedError();

  @override
  void pressDismissRun(String runId) => throw UnimplementedError();
}

final uploadRunsStateProvider =
    NotifierProvider.autoDispose<UploadRunsViewModel, UploadRunsState>(
      UploadRunsViewModel.new,
    );

final uploadRunsCommandsProvider = Provider.autoDispose<UploadRunsCommands>(
  (ref) => ref.watch(uploadRunsStateProvider.notifier),
);
