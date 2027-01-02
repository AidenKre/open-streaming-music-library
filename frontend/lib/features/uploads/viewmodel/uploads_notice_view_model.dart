import 'dart:developer' as developer;

import 'package:frontend/features/uploads/viewmodel/uploads_commands.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/uploads_notice.dart';
import 'package:frontend/services/uploads/upload_types.dart';
import 'package:frontend/services/uploads/uploads_notices.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:riverpod/riverpod.dart';

/// The last message about an action on the Uploads page, until it is dismissed
/// or the page is closed.
class UploadsNoticeViewModel extends ViewModel<UploadsNotice?>
    implements UploadsNoticeCommands {
  @override
  UploadsNotice? build() {
    keepWhileOpen(ref, const OpenUploads());
    return null;
  }

  @override
  void dismissNotice() => state = null;

  void _show(UploadsNotice notice) => state = notice;

  void _showFailure(Object error) => _show(
    uploadFailureNotice(
      error,
      unavailableText: ref.read(uploadsOverviewProvider)?.unavailableText,
    ),
  );
}

final uploadsNoticeProvider =
    NotifierProvider.autoDispose<UploadsNoticeViewModel, UploadsNotice?>(
      UploadsNoticeViewModel.new,
    );

final uploadsNoticeCommandsProvider =
    Provider.autoDispose<UploadsNoticeCommands>(
      (ref) => ref.watch(uploadsNoticeProvider.notifier),
    );

/// How the view models of the Uploads page act on the model: one action of a
/// kind at a time, and what it comes to is said in the page's notice.
mixin UploadActions<S> on ViewModel<S> {
  final _running = <Object>{};

  /// Called in every `build`: the notice lives as long as what writes it.
  void watchNotice() => ref.watch(uploadsNoticeProvider.notifier);

  bool isRunning(Object key) => _running.contains(key);

  /// Called when an action started or ended.
  void onRunningChanged() {}

  /// Runs [action] unless one with the same [key] is under way, and says the
  /// notice it ends with, if any. Once the page is closed nothing is said.
  Future<void> run(Object key, Future<UploadsNotice?> Function() action) async {
    if (!_running.add(key)) return;
    onRunningChanged();
    try {
      sayNotice(await action());
    } on UploadIntentMissing {
      // The upload went while the action was under way: nothing is left to do.
    } catch (error) {
      sayFailure(error);
    } finally {
      _running.remove(key);
      if (ref.mounted) onRunningChanged();
    }
  }

  void sayNotice(UploadsNotice? notice) {
    if (notice == null || !ref.mounted) return;
    ref.read(uploadsNoticeProvider.notifier)._show(notice);
  }

  /// Logs [error] and says [told], or else what [error] itself says.
  void sayFailure(Object error, {String? told}) {
    // The type only: a message can hold the path of a file.
    developer.log('${error.runtimeType}', name: 'Uploads');
    if (!ref.mounted) return;
    if (told != null) return sayNotice(UploadsNotice(told));
    ref.read(uploadsNoticeProvider.notifier)._showFailure(error);
  }
}
