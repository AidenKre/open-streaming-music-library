import 'dart:async';

import 'package:frontend/features/downloads/viewmodel/download_quality_prompt.dart';
import 'package:frontend/features/downloads/viewmodel/downloads_commands.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart' show failureMessageOf;
import 'package:frontend/services/quality_presets.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:riverpod/riverpod.dart';

typedef _Question = ({QualityPurpose purpose, Completer<QualityAnswer> answer});

/// The question for a quality of downloads, null while none is open. It is
/// asked from any page, so it is no part of the state of the Downloads page.
class DownloadQualityViewModel extends ViewModel<DownloadQualityPrompt?>
    implements DownloadQualityCommands {
  _Question? _question;
  late String _inUse;

  @override
  DownloadQualityPrompt? build() {
    _inUse = ref.watch(downloadQualityProvider);
    return _promptNow();
  }

  DownloadQualityPrompt? _promptNow() {
    final question = _question;
    if (question == null) return null;
    final (chosen, mark) = switch (question.purpose) {
      SetDefaultQuality() => (_inUse, 'In use'),
      DownloadInQuality() => (null, 'Default'),
    };
    return DownloadQualityPrompt(
      purpose: question.purpose,
      chosen: chosen,
      choices: [
        for (final quality in qualityPresets)
          QualityChoice(
            quality: quality,
            label: qualityLabel(quality),
            usage: qualityUsage(quality),
            compactUsage: qualityUsage(quality, isBrief: true),
            mark: quality == _inUse ? mark : null,
          ),
      ],
    );
  }

  void _show(_Question? question) {
    _question = question;
    state = _promptNow();
  }

  @override
  Future<QualityAnswer> askQuality(QualityPurpose purpose) {
    final replaced = _question;
    final question = (purpose: purpose, answer: Completer<QualityAnswer>());
    _show(question);
    replaced?.answer.complete(QualityAnswer.cancelled);
    return question.answer.future;
  }

  @override
  void chooseQuality(String quality) {
    final question = _question;
    if (question == null || !qualityPresets.contains(quality)) return;
    _show(null);
    question.answer.complete(_carryOut(question.purpose, quality));
  }

  @override
  void cancelQuality() {
    final question = _question;
    if (question == null) return;
    _show(null);
    question.answer.complete(QualityAnswer.cancelled);
  }

  Future<QualityAnswer> _carryOut(
    QualityPurpose purpose,
    String quality,
  ) async {
    final isDone = await switch (purpose) {
      SetDefaultQuality() => _setDefault(quality),
      // A runner of its own, as one ignores a download while another is out.
      DownloadInQuality(:final scope) => LibraryActionRunner(
        () => ref,
        onBusy: (_) {},
      ).download(scope, quality: quality),
    };
    return isDone ? QualityAnswer.done : QualityAnswer.failed;
  }

  Future<bool> _setDefault(String quality) async {
    final effects = ref.read(effectsCommandsProvider);
    final settings = ref.read(settingsProvider.notifier);
    final failure = await failureMessageOf(
      () => settings.set(Setting.downloadQuality, quality),
      settingNotSavedMessage,
    );
    if (failure != null) effects.showToast(ToastMessage(failure));
    return failure == null;
  }
}

final downloadQualityPromptProvider =
    NotifierProvider<DownloadQualityViewModel, DownloadQualityPrompt?>(
      DownloadQualityViewModel.new,
    );

final downloadQualityCommandsProvider = Provider<DownloadQualityCommands>(
  (ref) => ref.watch(downloadQualityPromptProvider.notifier),
);
