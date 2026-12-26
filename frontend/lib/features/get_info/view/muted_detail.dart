import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// A quiet sentence of a Get info page.
class MutedDetail extends StatelessWidget {
  const MutedDetail(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: Text(
      text,
      style: context.osml
          .type(.detail)
          .copyWith(color: context.osml.color(.textMuted)),
    ),
  );
}
