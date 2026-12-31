import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/auth/view/auth_card.dart';
import 'package:frontend/ui/design/layout.dart';

/// Where a page of a wide layout, or one of a tablet, stands: what it says at
/// the left, or above, and its form on a card of the width of the drawing.
class AuthColumns extends StatelessWidget {
  const AuthColumns({
    super.key,
    required this.head,
    required this.form,
    required this.cardHeight,
  });

  /// The mark, the title and what follows them.
  final Widget head;
  final Widget form;

  /// The least height of the card on a wide layout.
  final double cardHeight;

  static const cardWidth = 540.0;

  static const _padding = EdgeInsets.fromLTRB(_side, _top, _side, _bottom);
  static const _side = 40.0;
  static const _top = 52.0;
  static const _bottom = 32.0;

  static const _left = 80.0;
  static const _headTop = 68.0;
  static const _headWidth = 480.0;
  static const _cardTop = 110.0;

  /// Right of the card at the drawn width, and the least room beside it.
  static const _right = 100.0;
  static const _least = 16.0;
  static const _drawnWidth = 1280.0;

  static const _medium = EdgeInsets.symmetric(
    vertical: _stackedGap,
    horizontal: _least,
  );
  static const _stackedGap = 40.0;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) => layout.atLeast(.wide)
        ? LayoutBuilder(builder: (_, room) => _wide(room.maxWidth))
        : _stacked(),
  );

  Widget _wide(double width) {
    final right = (width - _drawnWidth + _right).clamp(_least, _right);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(
              left: _left,
              top: _headTop,
              right: _least,
            ),
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(width: _headWidth, child: head),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.only(top: _cardTop, bottom: _least, right: right),
          child: SizedBox(
            width: cardWidth,
            child: AuthCard(
              padding: _padding,
              minHeight: cardHeight,
              child: form,
            ),
          ),
        ),
      ],
    );
  }

  Widget _stacked() => Center(
    child: LayoutBuilder(
      builder: (_, room) => Padding(
        padding: _medium,
        child: SizedBox(
          width: math.min(cardWidth, room.maxWidth - 2 * _least),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 24,
            children: [
              head,
              AuthCard(padding: _padding, child: form),
            ],
          ),
        ),
      ),
    ),
  );
}
