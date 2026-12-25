import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/osml_theme.dart';

/// The [cards] of singles side by side in a line that scrolls sideways.
///
/// While there is more to the right, the line fades there under a button that
/// brings the next card.
class SinglesShelf extends StatefulWidget {
  const SinglesShelf({super.key, required this.cards});

  final List<Widget> cards;

  @override
  State<SinglesShelf> createState() => _SinglesShelfState();
}

class _SinglesShelfState extends State<SinglesShelf> {
  final _scroll = ScrollController();
  bool _hasMore = false;

  static const _cardWidth = 264.0;
  static const _gap = 16.0;
  static const _left = 18.0;
  static const _right = 16.0;

  static const _buttonSize = 44.0;
  static const _buttonRight = 12.0;
  static const _glide = Duration(milliseconds: 240);

  /// From where on the line fades, from the right edge of the page, and what is
  /// left of it on the way there.
  static const _fadeWidth = 98.0;
  static const _leftOfIt = [1.0, 0.5, 0.2, 0.05];

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_look);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _look() {
    final hasMore = _scroll.position.extentAfter > 1;
    if (hasMore != _hasMore) setState(() => _hasMore = hasMore);
  }

  void _showNext() {
    final position = _scroll.position;
    const step = _cardWidth + _gap;
    final next = ((position.pixels / step).floor() + 1) * step;
    final goal = next.clamp(0.0, position.maxScrollExtent);
    if (OsmlMotion.allowedOf(context)) {
      position
          .animateTo(goal, duration: _glide, curve: Curves.easeOut)
          .ignore();
    } else {
      position.jumpTo(goal);
    }
  }

  @override
  Widget build(BuildContext context) => Stack(
    alignment: .centerRight,
    children: [
      _faded(
        NotificationListener<ScrollMetricsNotification>(
          onNotification: (_) {
            _look();
            return true;
          },
          child: SingleChildScrollView(
            controller: _scroll,
            scrollDirection: .horizontal,
            clipBehavior: .none,
            padding: const EdgeInsets.only(left: _left, right: _right),
            child: Row(
              crossAxisAlignment: .start,
              spacing: _gap,
              children: [
                for (final card in widget.cards)
                  SizedBox(width: _cardWidth, child: card),
              ],
            ),
          ),
        ),
      ),
      if (_hasMore)
        Positioned(
          right: _buttonRight,
          child: SizedBox.square(
            dimension: _buttonSize,
            child: Button.signOnly(
              sign: .seeAll,
              label: 'More singles',
              kind: .primary,
              onTap: _showNext,
            ),
          ),
        ),
    ],
  );

  Widget _faded(Widget line) {
    final ink = context.osml.color(.text);
    return ShaderMask(
      blendMode: .dstIn,
      shaderCallback: (bounds) =>
          LinearGradient(
            colors: [
              for (final part in _leftOfIt)
                ink.withValues(alpha: _hasMore ? part : 1),
            ],
          ).createShader(
            Rect.fromLTRB(
              bounds.right - _fadeWidth,
              bounds.top,
              bounds.right,
              bounds.bottom,
            ),
          ),
      child: line,
    );
  }
}
