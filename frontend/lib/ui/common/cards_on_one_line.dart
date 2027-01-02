import 'package:flutter/widgets.dart';
import 'package:frontend/ui/common/cover_line.dart';

/// The first of the [cards], as many as fit beside each other, one at least.
class CardsOnOneLine extends StatelessWidget {
  const CardsOnOneLine({
    super.key,
    required this.cardWidth,
    required this.gap,
    required this.cards,
  });

  final double cardWidth;
  final double gap;
  final List<Widget> cards;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, room) {
      final line = CoverLine.fixed(room.maxWidth, cover: cardWidth, gap: gap);
      return Row(
        crossAxisAlignment: .start,
        spacing: gap,
        children: [
          for (final card in cards.take(line.count))
            SizedBox(width: cardWidth, child: card),
        ],
      );
    },
  );
}
