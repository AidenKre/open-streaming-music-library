import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/marquee.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/typed_width.dart';

/// The title of what plays over its artist, or what stands there while nothing
/// plays. It takes the room of both lines, so the title keeps its place without
/// [below].
class PlayerNames extends StatelessWidget {
  const PlayerNames(
    this.title, {
    super.key,
    required this.below,
    required this.belowStep,
  });

  final String title;

  /// Null for nothing below the title.
  final String? below;
  final OsmlType belowStep;

  static double heightAt(BuildContext context) => 38 * textScaleOf(context);

  /// The room at [context] in which twelve letters of a longer title are seen,
  /// before a '…'. All letters are equally wide, whatever their weight.
  static double leastWidthAt(BuildContext context) => typedWidth(
    context,
    TextSpan(text: '…' * 13, style: context.osml.type(.body)),
  ).ceilToDouble();

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return SizedBox(
      height: heightAt(context),
      child: OverflowBox(
        alignment: Alignment.topLeft,
        fit: .deferToChild,
        maxHeight: double.infinity,
        child: Marquee(
          spacing: 1,
          lines: [
            MarqueeLine(
              title,
              style: osml
                  .type(.body)
                  .copyWith(color: osml.color(.text), fontWeight: .w600),
            ),
            if (below case final below?)
              MarqueeLine(
                below,
                step: belowStep,
                style: osml
                    .type(belowStep)
                    .copyWith(
                      color: osml.color(.textMuted),
                      fontWeight: const FontWeight(320),
                    ),
              ),
          ],
        ),
      ),
    );
  }
}
