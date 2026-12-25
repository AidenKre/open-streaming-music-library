import 'package:frontend/features/downloads/viewmodel/download_quality_prompt.dart';
import 'package:frontend/features/downloads/viewmodel/downloads_commands.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

/// The question for a quality of downloads, null while none is open. It is
/// asked from any page, so it is no part of the state of the Downloads page.
class DownloadQualityViewModel extends ViewModel<DownloadQualityPrompt?>
    implements DownloadQualityCommands {
  @override
  DownloadQualityPrompt? build() => null;

  @override
  Future<QualityAnswer> askQuality(QualityPurpose purpose) =>
      throw UnimplementedError();

  @override
  void chooseQuality(String quality) => throw UnimplementedError();

  @override
  void cancelQuality() => throw UnimplementedError();
}

final downloadQualityPromptProvider =
    NotifierProvider<DownloadQualityViewModel, DownloadQualityPrompt?>(
      DownloadQualityViewModel.new,
    );

final downloadQualityCommandsProvider = Provider<DownloadQualityCommands>(
  (ref) => ref.watch(downloadQualityPromptProvider.notifier),
);
