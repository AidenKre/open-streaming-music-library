import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/typed_width.dart';

/// As many of [facts] as fit on one line, from the first on, joined with ' · '
/// in one [Text]: '2019 · 11 tracks · 41 min · FLAC'.
///
/// A fact that does not fit is left out whole, with all after it and without a
/// mark in its place. Only a first one that is too long by itself is cut. A
/// screen reader hears all of them. Without facts it takes no room.
class AlbumFactsLine extends StatelessWidget {
  const AlbumFactsLine(this.facts, {super.key});

  final List<String> facts;

  @override
  Widget build(BuildContext context) {
    if (facts.isEmpty) return const SizedBox.shrink();
    final style = context.osml
        .type(.body)
        .copyWith(color: context.osml.color(.textMuted));
    return LayoutBuilder(
      builder: (context, room) {
        bool fits(String line) =>
            typedWidth(
              context,
              TextSpan(text: line, style: style),
            ).ceilToDouble() <=
            room.maxWidth;

        var shown = facts.length;
        while (shown > 1 && !fits(_line(shown))) {
          shown--;
        }
        return Text(
          _line(shown),
          semanticsLabel: _line(facts.length),
          maxLines: 1,
          overflow: .ellipsis,
          style: style,
        );
      },
    );
  }

  /// The first [count] facts.
  String _line(int count) => facts.take(count).join(' · ');
}
