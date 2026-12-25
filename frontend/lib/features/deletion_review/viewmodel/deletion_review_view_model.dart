import 'package:frontend/features/deletion_review/viewmodel/deletion_review_commands.dart';
import 'package:frontend/features/deletion_review/viewmodel/deletion_review_state.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

class DeletionReviewViewModel extends ViewModel<DeletionReviewState>
    implements DeletionReviewCommands {
  DeletionReviewViewModel(this.request);

  final DeletionRequest request;

  @override
  DeletionReviewState build() => throw UnimplementedError();

  @override
  void pressCancel() => throw UnimplementedError();

  @override
  void pressDelete() => throw UnimplementedError();

  @override
  void pressRefresh(String id) => throw UnimplementedError();

  @override
  void pressRemove(String id) => throw UnimplementedError();

  @override
  void pressReviewAgain() => throw UnimplementedError();

  @override
  void typeNumber(String text) => throw UnimplementedError();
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
