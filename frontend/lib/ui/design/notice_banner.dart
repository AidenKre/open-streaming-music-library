import 'package:flutter/widgets.dart';

import 'progress_bar.dart';
import 'sign.dart';
import 'tokens.dart';

/// How much a [NoticeBanner] matters. Each has a sign and an ink of its own,
/// and a word that a screen reader says before the title.
enum NoticeSeverity {
  /// Good to know: [OsmlSign.info] in [OsmlColor.firstInk], 'Information'. Its
  /// three characters are set smaller than the others, clear of the band and
  /// the texts.
  info,

  /// Something does not work as usual: [OsmlSign.close] in
  /// [OsmlColor.warning], 'Warning'.
  warning,

  /// Something failed or waits for an answer: [OsmlSign.attention] in
  /// [OsmlColor.error], 'Error'.
  error,
}

/// A notice that stays above the player until it is over or dismissed: a band
/// along its left edge and a sign, both in the ink of its [severity], the
/// [title] and the [detail] under it, and an x at the right.
///
/// It is as wide as its parent makes it and 58 pixels high, with the lines in
/// the middle of the height, a [title] alone too. A text that is too long goes
/// on in more lines, as far to the right as the frame of the x, and the banner
/// grows. The sign and the texts stand 4 pixels further in on a wide layout.
/// The ground is a cut paper in [OsmlColor.panel].
///
/// A screen reader hears the severity, the title and the detail as one item and
/// the x as another, 'Dismiss Offline'.
class NoticeBanner extends StatelessWidget {
  const NoticeBanner({
    super.key,
    required this.severity,
    required this.title,
    this.detail,
    this.progress,
    required this.onDismiss,
  }) : assert(title != '', 'A notice needs a title.');

  final NoticeSeverity severity;
  final String title;

  /// A sentence under [title]; null when there is none.
  final String? detail;

  /// The part that is done, from 0 to 1, as a [ProgressBar] below the texts.
  /// Null when nothing is under way or the part is not known: then there is no
  /// bar.
  final double? progress;

  /// Called for a press on the x. The parent then takes the banner away.
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
