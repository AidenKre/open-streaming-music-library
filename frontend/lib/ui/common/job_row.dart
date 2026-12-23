import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

import 'job_row_face.dart';
import 'job_row_words.dart';

/// How a job stands. Each has a sign in an ink of its own, and a word that a
/// screen reader says after the title.
enum JobStatus {
  /// `OsmlSign.pending` in `OsmlColor.firstInk`, 'In progress'.
  running,

  /// `OsmlSign.done` in `OsmlColor.success`, 'Done'.
  done,

  /// Left out for a reason, such as a file that the server has already:
  /// `OsmlSign.pending` in `OsmlColor.warning`, 'Skipped'.
  skipped,

  /// Over, with a part of it not done: `OsmlSign.attention` in
  /// `OsmlColor.warning`, 'Warning'.
  incomplete,

  /// `OsmlSign.close` in `OsmlColor.error`, 'Error'. The details of the job are
  /// in that ink too.
  failed,
}

/// How far a job has come: the [part] that is done, from 0 to 1, or null while
/// it is not known. What lies outside is shown and spoken as the nearer end.
typedef JobProgress = ({double? part});

/// Something that runs, waits or is over: a download, an upload, a conversion,
/// a deletion.
///
/// It is as wide as the room it is given. The [title] goes on in a second line
/// and is cut with '…' after that. The [details] are never cut: where one line
/// is too short for all, it breaks between two of them first, and one that is
/// too long by itself goes on in more lines.
///
/// The [buttons] stand side by side at the right end, 8 pixels apart, where
/// that leaves the texts 160 pixels or more. Otherwise they begin under the
/// texts, at their left edge, in as many lines as they need.
///
/// On a compact layout the percent stands at the end of the line of the title,
/// the sign of a row with a [cover] in the first line of the details, and the
/// progress line along the bottom, in the place of the thin rule that ends
/// every other row. On a wider layout the sign has a column of its own, the
/// percent stands before the buttons, and the progress line under the texts.
///
/// A screen reader finds the row as one item, 'Second Sky, Error, The
/// conversion failed.', with the percent as its value, and each button as an
/// item of its own.
class JobRow extends StatelessWidget {
  JobRow({
    super.key,
    this.cover,
    required this.title,
    this.details = const [],
    this.status,
    this.progress,
    this.buttons = const [],
  }) : assert(title != '', 'A job needs a title.'),
       assert(buttons.length <= 3, 'A job has at most three buttons.'),
       assert(
         buttons.every((button) => button.size == .low),
         'Rows are close together, so their buttons are low.',
       );

  /// The picture, in a square of 40 pixels. It is not spoken. Without it the
  /// texts begin further to the left.
  final Widget? cover;

  final String title;

  /// What is known of it, typed under the [title] with dots between: 'Waiting',
  /// '30 MB'.
  final List<String> details;

  /// Null for a job that needs no sign, such as one that waits.
  final JobStatus? status;

  /// Null for a job that does not run. While the part is not known, there is a
  /// progress line and no percent.
  final JobProgress? progress;

  /// At most three, each of [ButtonSize.low], the main one first.
  final List<Button> buttons;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: Semantics(
      container: true,
      explicitChildNodes: true,
      label: spokenText,
      value: percent,
      child: OsmlLayoutBuilder(
        builder: (_, layout) =>
            JobRowFace(this, isWide: layout.atLeast(.medium)),
      ),
    ),
  );
}
