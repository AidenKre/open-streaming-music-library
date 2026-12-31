import 'package:frontend/ui/design/percent_text.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/tokens.dart';

import 'job_row.dart';

/// What a [JobRow] says of its job beside its texts.
extension JobRowWords on JobRow {
  /// Null while it is not known, and for a job that does not run.
  String? get percent => switch (progress?.part) {
    null => null,
    final part => percentText(part.clamp(0, 1)),
  };

  /// For a screen reader, without the [percent]. Where that is not known, only
  /// the word of a status tells a job that runs from one that waits.
  String get spokenText {
    final spokenStatus = switch (progress) {
      (part: null) => status ?? JobStatus.running,
      _ => status,
    };
    return [
      title,
      if (speaksStatus) ?spokenStatus?.word,
      ...details,
    ].join(', ');
  }
}

/// How a [JobStatus] is shown and spoken.
extension JobStatusLook on JobStatus {
  OsmlSign get sign => _look.sign;
  OsmlColor get ink => _look.ink;
  String get word => _look.word;

  /// Of the details of the job.
  OsmlColor get detailsInk => _look.detailsInk;

  ({OsmlSign sign, OsmlColor ink, String word, OsmlColor detailsInk})
  get _look => switch (this) {
    .running => (
      sign: .pending,
      ink: .firstInk,
      word: 'In progress',
      detailsInk: .textMuted,
    ),
    .done => (sign: .done, ink: .success, word: 'Done', detailsInk: .textMuted),
    .skipped => (
      sign: .pending,
      ink: .warning,
      word: 'Skipped',
      detailsInk: .textMuted,
    ),
    .incomplete => (
      sign: .attention,
      ink: .warning,
      word: 'Warning',
      detailsInk: .textMuted,
    ),
    .failed => (sign: .close, ink: .error, word: 'Error', detailsInk: .error),
  };
}
