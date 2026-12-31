import 'package:flutter/widgets.dart';
import 'package:frontend/models/app_name.dart';
import 'package:frontend/ui/design/app_mark.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/tokens.dart';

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
