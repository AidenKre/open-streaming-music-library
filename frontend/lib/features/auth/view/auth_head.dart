import 'package:flutter/widgets.dart';
import 'package:frontend/models/app_name.dart';
import 'package:frontend/ui/design/app_mark.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

/// What a server does with what is sent to it, said before an account is used.
const storesSentence =
    'This server stores your music and records what you play.';

/// One line of the pages before the app is open.
class AuthText extends StatelessWidget {
  const AuthText(
    this.text, {
    super.key,
    this.step = OsmlType.body,
    this.ink = OsmlColor.text,
    this.textAlign = TextAlign.start,
    this.height,
  });

  /// A line below another that says less.
  const AuthText.quiet(
    this.text, {
    super.key,
    this.textAlign = TextAlign.start,
    this.step = OsmlType.detail,
    this.height,
  }) : ink = OsmlColor.textMuted;

  final String text;
  final OsmlType step;
  final OsmlColor ink;
  final TextAlign textAlign;

  /// The height of a line in type sizes, where it is not that of [step].
  final double? height;

  @override
  Widget build(BuildContext context) => Text(
    text,
    textAlign: textAlign,
    style: context.osml
        .type(step)
        .copyWith(color: context.osml.color(ink), height: height),
  );
}

/// The app's mark above the title of a page.
class AuthHead extends StatelessWidget {
  const AuthHead({
    super.key,
    required this.title,
    required this.titleStep,
    this.isCentered = false,
    this.belowMark = 0,
  });

  final String title;
  final OsmlType titleStep;
  final bool isCentered;

  /// Between the mark and the title.
  final double belowMark;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: isCentered
        ? CrossAxisAlignment.center
        : CrossAxisAlignment.start,
    children: [
      AppMark(lettering: appName.toLowerCase(), label: appName),
      SizedBox(height: belowMark),
      Display(
        title,
        step: titleStep,
        textAlign: isCentered ? TextAlign.center : TextAlign.start,
      ),
    ],
  );
}
