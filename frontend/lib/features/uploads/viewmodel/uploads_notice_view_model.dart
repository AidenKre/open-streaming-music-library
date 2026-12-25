import 'package:frontend/features/uploads/viewmodel/uploads_commands.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/uploads_notice.dart';
import 'package:riverpod/riverpod.dart';

class UploadsNoticeViewModel extends ViewModel<UploadsNotice?>
    implements UploadsNoticeCommands {
  @override
  UploadsNotice? build() => throw UnimplementedError();

  @override
  void dismissNotice() => throw UnimplementedError();
}

final uploadsNoticeProvider =
    NotifierProvider.autoDispose<UploadsNoticeViewModel, UploadsNotice?>(
      UploadsNoticeViewModel.new,
    );

final uploadsNoticeCommandsProvider =
    Provider.autoDispose<UploadsNoticeCommands>(
      (ref) => ref.watch(uploadsNoticeProvider.notifier),
    );
