import 'package:flutter/widgets.dart';

import 'sign.dart';
import 'tokens.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// How much a notice matters. Each has a sign and an ink of its own, and a
/// word that a screen reader says before the title.
enum NoticeSeverity {
  /// Good to know. Its three characters are set smaller than the others, clear
  /// of the band of a banner and its texts.
  info(.info, .extraSmall, .firstInk, 'Information'),

  /// Something does not work as usual.
  warning(.close, .extraLarge, .warning, 'Warning'),

  /// Something failed or waits for an answer.
  error(.attention, .extraLarge, .error, 'Error');

  const NoticeSeverity(this.sign, this.signSize, this.ink, this.word);

  final OsmlSign sign;
  final SignSize signSize;
  final OsmlColor ink;
  final String word;
}

/// The sign of a [severity] in its ink, in the middle of its room. A screen
/// reader does not hear it: whoever shows it says the word with the texts.
class NoticeSign extends StatelessWidget {
  const NoticeSign(this.severity, {super.key});

  final NoticeSeverity severity;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Center(
      child: Sign(
        severity.sign,
        label: severity.word,
        size: severity.signSize,
        ink: severity.ink,
      ),
    ),
  );
}
