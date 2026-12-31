import 'package:flutter/widgets.dart';
import 'package:frontend/features/player/view/now_playing_texts.dart';
import 'package:frontend/ui/design/marquee.dart';
import 'package:frontend/ui/design/tokens.dart';

/// The title of the current track on one line, which scrolls where it is too
/// long.
class PlayerTitle extends StatelessWidget {
  const PlayerTitle(this.title, {super.key, required this.step});

  final String title;
  final OsmlType step;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    header: true,
    label: title,
    excludeSemantics: true,
    child: Marquee(
      lines: [
        MarqueeLine(
          title.toUpperCase(),
          step: step,
          print: (letters) => NowPlayingTitle(letters, step: step),
        ),
      ],
    ),
  );
}
