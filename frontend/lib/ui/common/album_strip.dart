import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/typed_width.dart';

/// The first [covers] of an artist's albums as small squares side by side, as
/// many as there is room for and at least one. One that was shown keeps its
/// state while there is no room for it, so that it is not loaded again.
class AlbumStrip extends StatefulWidget {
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

  @override
  State<AlbumStrip> createState() => _AlbumStripState();
}

class _AlbumStripState extends State<AlbumStrip> {
  static const _gap = 12.0;

  /// The most covers that were shown at a time.
  int _kept = 0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, room) {
      var shown = math.min(widget.most, widget.covers.length);
      while (shown > 1 && _widthOf(context, shown) > room.maxWidth) {
        shown--;
      }
      _kept = math.max(_kept, shown);
      return Row(
        children: [
          for (final (index, cover) in widget.covers.take(_kept).indexed)
            Visibility(
              visible: index < shown,
              maintainState: true,
              child: Padding(
                padding: EdgeInsets.only(left: index == 0 ? 0 : _gap),
                child: SizedBox.square(
                  dimension: AlbumStrip.coverSize,
                  child: cover,
                ),
              ),
            ),
          if (_restAfter(shown) case final rest?)
            Flexible(
              child: Padding(
                padding: const EdgeInsets.only(left: _gap),
                child: Text.rich(_typed(context.osml, rest), maxLines: 1),
              ),
            ),
        ],
      );
    },
  );

  double _widthOf(BuildContext context, int shown) =>
      shown * (AlbumStrip.coverSize + _gap) -
      _gap +
      switch (_restAfter(shown)) {
        null => 0,
        final rest =>
          _gap + typedWidth(context, _typed(context.osml, rest)).ceil(),
      };

  /// How many albums are left after [shown] covers; null where nothing says so.
  int? _restAfter(int shown) {
    final rest = (widget.albumCount ?? 0) - shown;
    return shown > 0 && rest > 0 ? rest : null;
  }

  TextSpan _typed(OsmlTokens osml, int rest) => TextSpan(
    text: '+$rest',
    style: osml.type(.body).copyWith(color: osml.color(.textMuted)),
  );
}
