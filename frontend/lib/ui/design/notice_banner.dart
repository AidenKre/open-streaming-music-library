import 'package:flutter/widgets.dart';

import 'cut_paper.dart';
import 'dismiss_button.dart';
import 'layout.dart';
import 'notice_lines.dart';
import 'osml_theme.dart';
import 'progress_bar.dart';
import 'sign.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';

// The measures here are from the approved drawing: see tokens.dart.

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
/// grows, as it does for the bar of a [progress]. The sign and the texts stand
/// 4 pixels further in on a wide layout. The ground is a cut paper in
/// [OsmlColor.panel].
///
/// A screen reader hears the severity, the title and the detail as one item and
/// the x as another, 'Dismiss Offline'. A [progress] is an item of its own
/// between them, with the title and the percentage, or the title alone while
/// the part that is done is unknown.
class NoticeBanner extends StatelessWidget {
  const NoticeBanner({
    super.key,
    required this.severity,
    required this.title,
    this.detail,
    this.progress,
    this.onTap,
    required this.onDismiss,
  }) : assert(title != '', 'A notice needs a title.');

  final NoticeSeverity severity;
  final String title;

  /// A sentence under [title]; null when there is none.
  final String? detail;

  /// How far the work is that the notice is about, as a [ProgressBar] below the
  /// texts. Null when nothing is under way: then there is no bar.
  final WorkProgress? progress;

  /// Called for a press on the paper outside the x; null for a banner that only
  /// tells.
  final VoidCallback? onTap;

  /// Called for a press on the x. The parent then takes the banner away.
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    // Keeps a press on the paper from what is behind it.
    child: MouseRegion(
      child: CustomPaint(
        painter: CutPaperPainter(
          color: context.osml.color(.panel),
          cut: (seed: 77, amplitude: 1.4),
        ),
        child: OsmlLayoutBuilder(builder: _buildParts),
      ),
    ),
  );

  Widget _buildParts(BuildContext context, OsmlLayout layout) {
    final (:sign, :signSize, :ink, :word) = _lookOf(severity);
    final signsLeft = layout.responsive<double>(compact: 6, wide: 10);
    final targetsRight = layout.responsive<double>(compact: 4, wide: 2);
    // The frame of the x stands in the middle of its target.
    final toFramesLeft =
        (DismissButton.targetSize.width + DismissButton.frameSize.width) / 2;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: 6,
          child: CustomPaint(
            painter: CutPaperPainter(
              color: context.osml.color(ink),
              cut: (seed: 4, amplitude: 0.5),
            ),
          ),
        ),
        Positioned(
          left: signsLeft,
          top: 0,
          bottom: 0,
          width: 36,
          child: ExcludeSemantics(
            child: Center(
              child: Sign(sign, label: word, size: signSize, ink: ink),
            ),
          ),
        ),
        NoticeLines(
          title: title,
          titleStyle: const TextStyle(fontWeight: OsmlWeight.strong),
          detail: detail,
          spokenFirst: word,
          left: signsLeft + 38,
          right: targetsRight + toFramesLeft,
          below: switch (progress) {
            null => null,
            (:final part) => Padding(
              // The marks at its ends reach past it.
              padding: const EdgeInsets.only(left: 3, right: 8),
              child: ProgressBar(label: title, value: part),
            ),
          },
        ),
        Positioned(
          right: targetsRight,
          top: 0,
          bottom: 0,
          child: Center(
            child: DismissButton(label: 'Dismiss $title', onTap: onDismiss),
          ),
        ),
      ],
    );
  }
}

typedef _Look = ({
  OsmlSign sign,
  SignSize signSize,
  OsmlColor ink,
  String word,
});

_Look _lookOf(NoticeSeverity severity) => switch (severity) {
  .info => (
    sign: .info,
    signSize: .extraSmall,
    ink: .firstInk,
    word: 'Information',
  ),
  .warning => (
    sign: .close,
    signSize: .extraLarge,
    ink: .warning,
    word: 'Warning',
  ),
  .error => (
    sign: .attention,
    signSize: .extraLarge,
    ink: .error,
    word: 'Error',
  ),
};
