import 'package:flutter/widgets.dart';
import 'package:frontend/features/auth/view/auth_head.dart';
import 'package:frontend/features/auth/view/auth_text.dart';
import 'package:frontend/ui/design/tokens.dart';

/// A page of a phone that stands on the paper itself, with the server it is
/// for at its foot.
class SignedOutColumn extends StatelessWidget {
  const SignedOutColumn({
    super.key,
    required this.title,
    required this.titleStep,
    required this.markTop,
    required this.belowTitle,
    required this.form,
    this.foot,
    this.belowMark = 34,
  });

  final String title;
  final OsmlType titleStep;
  final double markTop;
  final double belowMark;
  final double belowTitle;
  final Widget form;
  final String? foot;

  static const _sides = EdgeInsets.symmetric(horizontal: _side);
  static const _side = 16.0;
  static const _footInsets = EdgeInsets.fromLTRB(_side, _side, _side, _footGap);
  static const _footGap = 34.0;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: _sides,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: markTop),
            AuthHead(
              title: title,
              titleStep: titleStep,
              isCentered: true,
              belowMark: belowMark,
            ),
            SizedBox(height: belowTitle),
            form,
          ],
        ),
      ),
      if (foot case final foot?)
        Padding(
          padding: _footInsets,
          child: AuthText.quiet(foot, textAlign: TextAlign.center),
        ),
    ],
  );
}
