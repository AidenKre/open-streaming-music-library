import 'package:riverpod/riverpod.dart';

/// How many files each upload's folder held that are no audio files, by the
/// upload's id. It is known only for the folders that were added or chosen
/// again since the app started.
class IgnoredFiles extends Notifier<Map<String, int>> {
  @override
  Map<String, int> build() => const {};

  void remember(String runId, int files) => state = {...state, runId: files};
}

final ignoredFilesProvider = NotifierProvider<IgnoredFiles, Map<String, int>>(
  IgnoredFiles.new,
);
