import 'package:frontend/features/upload_review/viewmodel/upload_review_commands.dart';
import 'package:frontend/features/upload_review/viewmodel/upload_review_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

/// The review of an upload, one file at a time. It lives as long as its page is
/// open on some tab.
class UploadReviewViewModel extends ViewModel<UploadReviewState>
    implements UploadReviewCommands {
  UploadReviewViewModel(this.opened);

  /// The page as it was opened.
  final OpenUploadReview opened;

  @override
  UploadReviewState build() => throw UnimplementedError();

  @override
  void pressNext() => throw UnimplementedError();

  @override
  void pressPrevious() => throw UnimplementedError();

  @override
  void changeTag(String key, Object? value) => throw UnimplementedError();

  @override
  void setWritesTags({required bool writesTags}) => throw UnimplementedError();

  @override
  void pressConfirm(ShownFile shown) => throw UnimplementedError();

  @override
  void pressSkip(ShownFile shown) => throw UnimplementedError();

  @override
  void pressCancelFile(ShownFile shown) => throw UnimplementedError();

  @override
  void pressTryAgainFile(ShownFile shown) => throw UnimplementedError();

  @override
  void pressTryAgain() => throw UnimplementedError();

  @override
  void pressRefresh() => throw UnimplementedError();

  @override
  void pressShowNewFiles() => throw UnimplementedError();

  @override
  void pressPreview() => throw UnimplementedError();

  @override
  void pressViewTrack(String trackUuid) => throw UnimplementedError();

  @override
  void dismissNotice() => throw UnimplementedError();
}

final uploadReviewStateProvider = NotifierProvider.autoDispose
    .family<UploadReviewViewModel, UploadReviewState, OpenUploadReview>(
      UploadReviewViewModel.new,
    );

final uploadReviewCommandsProvider = Provider.autoDispose
    .family<UploadReviewCommands, OpenUploadReview>(
      (ref, opened) => ref.watch(uploadReviewStateProvider(opened).notifier),
    );
