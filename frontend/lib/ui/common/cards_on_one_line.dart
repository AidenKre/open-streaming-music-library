import 'dart:math' as math;

import 'package:flutter/widgets.dart';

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
      final fitting = (room.maxWidth + gap) ~/ (cardWidth + gap);
      return Row(
        crossAxisAlignment: .start,
        spacing: gap,
        children: [
          for (final card in cards.take(math.max(1, fitting)))
            SizedBox(width: cardWidth, child: card),
        ],
      );
    },
  );
}
