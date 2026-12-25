import 'dart:math' as math;

import 'row_buttons.dart';

/// How far below the top of an artist's row each of its parts begins.
///
/// '...' stands in the middle of the row, or in the line of the name where
/// there are play buttons, which then stand under it. No two buttons share a
/// pixel.
class ArtistRowPlaces {
  ArtistRowPlaces({
    required this.nameHeight,
    required this.factsHeight,
    required bool isWide,
    required this.isRuled,
    required this.hasMore,
    required this.hasButtons,
    required this.hasActions,
  }) : _above = isWide ? 6 : 0,
       _below = isWide ? 2 : 0;

  /// The side of Play and of Shuffle.
  static const buttonSize = 48.0;

  static const moreLook = RowMoreLook.framed;
  static final double _moreHeight = moreLook.target.height;
  static const moreGap = 4.0;

  /// The room that '...' takes, with the gap before it.
  static final double moreWidth = moreLook.target.width + moreGap;

  static final double _actionsHeight = RowActionButtons.smallHeight;
  static const _leastHeight = 52.0;
  static const _leastAboveName = 4.0;

  /// How far the target of a round button reaches above its ring and may lie
  /// under the name.
  static const _aboveRing = 3.5;

  final double nameHeight;

  /// Of all that stands under the name, the moving bars too, with the gap
  /// between it and the name.
  final double factsHeight;
  final bool isRuled;
  final bool hasMore;
  final bool hasButtons;

  /// Whether it has actions, shown or not.
  final bool hasActions;

  /// More room above and below on a wide layout.
  final double _above;
  final double _below;

  bool get _hasMoreOverButtons => hasMore && hasButtons;

  double get name {
    final free = _hasMoreOverButtons
        ? _moreHeight - nameHeight
        : _leastHeight - nameHeight - factsHeight;
    return _above + math.max(_leastAboveName, free / 2);
  }

  double get picture =>
      _above + 7 + (_hasMoreOverButtons ? name - _above - _leastAboveName : 0);

  double get actions {
    if (_hasMoreOverButtons) return _above + 7;
    // The name alone is in the middle of the row.
    if (factsHeight == 0 && !hasButtons) {
      return name + (nameHeight - _actionsHeight) / 2;
    }
    return _above - 4;
  }

  /// Where the line begins that holds the name and the actions.
  double get nameLine => hasActions ? math.min(name, actions) : name;

  double get buttons => [
    name + nameHeight - _aboveRing,
    if (hasMore) more + _moreHeight,
    if (hasActions) actions + _actionsHeight,
  ].reduce(math.max);

  double get more => hasButtons ? _above : (height - _moreHeight) / 2;

  double get height =>
      [
        _above + _leastHeight,
        name + nameHeight + factsHeight + (isRuled ? 11.5 : _leastAboveName),
        if (hasButtons) buttons + buttonSize + (isRuled ? 2.5 : 0),
      ].reduce(math.max) +
      _below;
}
