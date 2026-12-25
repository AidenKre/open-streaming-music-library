import 'package:frontend/features/uploads/viewmodel/upload_children_state.dart';
import 'package:frontend/features/uploads/viewmodel/uploads_commands.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

/// The page of an archive's files. It lives as long as its page is open on some
/// tab, and its reads end with it.
class UploadChildrenViewModel extends ViewModel<UploadChildrenState>
    implements UploadChildrenCommands {
  UploadChildrenViewModel(this.opened);

  final OpenUploadChildren opened;

  @override
  UploadChildrenState build() => throw UnimplementedError();

  @override
  void loadMore() => throw UnimplementedError();

  @override
  void pressTryAgain() => throw UnimplementedError();

  @override
  void pressReview(String itemUuid) => throw UnimplementedError();
}

final uploadChildrenStateProvider = NotifierProvider.autoDispose
    .family<UploadChildrenViewModel, UploadChildrenState, OpenUploadChildren>(
      UploadChildrenViewModel.new,
    );

final uploadChildrenCommandsProvider = Provider.autoDispose
    .family<UploadChildrenCommands, OpenUploadChildren>(
      (ref, opened) => ref.watch(uploadChildrenStateProvider(opened).notifier),
    );
