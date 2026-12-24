import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/typed_width.dart';

/// The first [covers] of an artist's albums as small squares side by side, as
/// many as there is room for and at least one.
class AlbumStrip extends StatelessWidget {
  const AlbumStrip(
    this.covers, {
    super.key,
    required this.most,
    required this.albumCount,
  });

  final List<Widget> covers;

  /// How many are shown where there is room.
  final int most;

  /// How many albums there are. Those that are not shown stand after the covers
  /// as '+3'; null for no number.
  final int? albumCount;

  static const coverSize = 38.0;
  static const _gap = 12.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, room) {
      var shown = math.min(most, covers.length);
      while (shown > 1 && _widthOf(context, shown) > room.maxWidth) {
        shown--;
      }
      return Row(
        spacing: _gap,
        children: [
          for (final cover in covers.take(shown))
            SizedBox.square(dimension: coverSize, child: cover),
          if (_restAfter(shown) case final rest?)
            Flexible(child: Text.rich(_typed(context.osml, rest), maxLines: 1)),
        ],
      );
    },
  );

  double _widthOf(BuildContext context, int shown) =>
      shown * (coverSize + _gap) -
      _gap +
      switch (_restAfter(shown)) {
        null => 0,
        final rest =>
          _gap + typedWidth(context, _typed(context.osml, rest)).ceil(),
      };

  /// How many albums are left after [shown] covers; null where nothing says so.
  int? _restAfter(int shown) {
    final rest = (albumCount ?? 0) - shown;
    return shown > 0 && rest > 0 ? rest : null;
  }

  TextSpan _typed(OsmlTokens osml, int rest) => TextSpan(
    text: '+$rest',
    style: osml.type(.body).copyWith(color: osml.color(.textMuted)),
  );
}
