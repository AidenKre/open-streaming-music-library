import 'package:frontend/features/upload_review/viewmodel/duplicate_choices_state.dart';
import 'package:frontend/features/upload_review/viewmodel/upload_review_commands.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/upload_duplicate_answer.dart';
import 'package:riverpod/riverpod.dart';

/// The answers about the possible duplicates of the file on screen.
class DuplicateChoicesViewModel extends ViewModel<DuplicateChoices>
    implements DuplicateChoicesCommands {
  DuplicateChoicesViewModel(this.opened);

  /// The page as it was opened.
  final OpenUploadReview opened;

  @override
  DuplicateChoices build() => throw UnimplementedError();

  @override
  void pressAnswer(ShownFile shown, DuplicateAnswer answer) =>
      throw UnimplementedError();

  @override
  void pressPlayTrack(String trackUuid) => throw UnimplementedError();
}

final duplicateChoicesProvider = NotifierProvider.autoDispose
    .family<DuplicateChoicesViewModel, DuplicateChoices, OpenUploadReview>(
      DuplicateChoicesViewModel.new,
    );

final duplicateChoicesCommandsProvider = Provider.autoDispose
    .family<DuplicateChoicesCommands, OpenUploadReview>(
      (ref, opened) => ref.watch(duplicateChoicesProvider(opened).notifier),
    );
