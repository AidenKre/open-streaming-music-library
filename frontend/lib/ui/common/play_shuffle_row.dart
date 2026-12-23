import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// How wide the two buttons are where they have the room, and the gap between
/// them.
typedef _Widths = ({double play, double shuffle, double gap});

const _Widths _onCompact = (play: 136, shuffle: 146, gap: 12);
const _Widths _onWide = (play: 132, shuffle: 150, gap: 14);

/// Also the height of their touch targets, which are otherwise higher.
const _buttonHeight = 44.0;

/// Plays all that a page shows: the buttons Play and Shuffle beside each other,
/// Play the main one.
///
/// Play is 136 pixels wide and Shuffle 146, 12 apart; on a wide layout they are
/// 132 and 150 and 14 apart. In less room they are narrower, and where that is
/// not enough Shuffle stands below Play. In a wider place they begin at its
/// left and stay as they are. The row has no margins.
///
/// A screen reader finds two buttons, 'Play' and 'Shuffle', and after them the
/// reason why they are off, where there is one.
class PlayShuffleRow extends StatelessWidget {
  const PlayShuffleRow({
    super.key,
    this.enabled = true,
    this.disabledBecause,
    this.isBusy = false,
    required this.onPlay,
    required this.onShuffle,
  }) : assert(disabledBecause != '', 'A row that is off says why.');

  /// Whether there is anything to play. In a row that is off without a reason,
  /// such as that of an empty list, both buttons are off and nothing says why.
  final bool enabled;

  /// Why nothing can be played now, a sentence in a line below the buttons:
  /// 'Nothing here plays offline.' Null while nothing is in the way. With a
  /// reason both buttons are off, whatever [enabled] says, and stay where they
  /// are.
  final String? disabledBecause;

  /// Whether what one of the buttons started still goes on. Until then neither
  /// takes a press, both show it, and the row stays as large as it was.
  final bool isBusy;

  final VoidCallback onPlay;
  final VoidCallback onShuffle;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final reason = disabledBecause;
    final isOn = enabled && reason == null;
    return OsmlTextScaleCap(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: osml.space(.sm),
        children: [
          OsmlLayoutBuilder(
            builder: (_, layout) => _TwoButtons(
              widths: layout.responsive(compact: _onCompact, wide: _onWide),
              lineSpacing: osml.space(.sm),
              play: Button(
                label: 'Play',
                sign: .play,
                kind: .primary,
                enabled: isOn,
                isBusy: isBusy,
                onTap: onPlay,
              ),
              shuffle: Button(
                label: 'Shuffle',
                sign: .shuffle,
                enabled: isOn,
                isBusy: isBusy,
                onTap: onShuffle,
              ),
            ),
          ),
          if (reason != null)
            Semantics(
              container: true,
              child: Text(
                reason,
                style: osml
                    .type(.detail)
                    .copyWith(color: osml.color(.textMuted)),
              ),
            ),
        ],
      ),
    );
  }
}

/// [play] and [shuffle] beside each other, or below each other where their
/// labels have no room beside each other.
class _TwoButtons extends MultiChildRenderObjectWidget {
  _TwoButtons({
    required this.widths,
    required this.lineSpacing,
    required Widget play,
    required Widget shuffle,
  }) : super(children: [play, shuffle]);

  final _Widths widths;

  /// The room between the two where they stand below each other.
  final double lineSpacing;

  @override
  _RenderTwoButtons createRenderObject(BuildContext context) =>
      _RenderTwoButtons(widths, lineSpacing);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTwoButtons renderObject,
  ) => renderObject
    ..widths = widths
    ..lineSpacing = lineSpacing;
}

class _ButtonPlace extends ContainerBoxParentData<RenderBox> {}

class _RenderTwoButtons extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _ButtonPlace>,
        RenderBoxContainerDefaultsMixin<RenderBox, _ButtonPlace> {
  _RenderTwoButtons(this._widths, this._lineSpacing);

  _Widths _widths;
  set widths(_Widths value) {
    if (value == _widths) return;
    _widths = value;
    markNeedsLayout();
  }

  double _lineSpacing;
  set lineSpacing(double value) {
    if (value == _lineSpacing) return;
    _lineSpacing = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _ButtonPlace) child.parentData = _ButtonPlace();
  }

  @override
  void performLayout() {
    final room = constraints.maxWidth;
    final play = firstChild!;
    final shuffle = lastChild!;
    final beside = _widthsBeside(play, shuffle, room - _widths.gap);

    _layOut(play, beside?.play ?? math.min(_widths.play, room));
    _layOut(shuffle, beside?.shuffle ?? math.min(_widths.shuffle, room));
    final shuffleAt = beside == null
        ? Offset(0, _buttonHeight + _lineSpacing)
        : Offset(play.size.width + _widths.gap, 0);
    (shuffle.parentData! as _ButtonPlace).offset = shuffleAt;

    final both = (Offset.zero & play.size).expandToInclude(
      shuffleAt & shuffle.size,
    );
    size = constraints.constrain(both.size);
  }

  /// How wide the two are beside each other in [room], or null where a label
  /// would be broken. What is missing is taken from the sides of both labels,
  /// the same part of each.
  ({double play, double shuffle})? _widthsBeside(
    RenderBox play,
    RenderBox shuffle,
    double room,
  ) {
    final missing = _widths.play + _widths.shuffle - room;
    if (missing <= 0) return (play: _widths.play, shuffle: _widths.shuffle);
    final playSpare = _spareOf(play, _widths.play);
    final shuffleSpare = _spareOf(shuffle, _widths.shuffle);
    final spare = playSpare + shuffleSpare;
    if (missing > spare) return null;
    return (
      play: _widths.play - missing * playSpare / spare,
      shuffle: _widths.shuffle - missing * shuffleSpare / spare,
    );
  }

  /// How much narrower than [width] a [button] can be with its label whole.
  double _spareOf(RenderBox button, double width) =>
      math.max(0, width - button.getMinIntrinsicWidth(double.infinity));

  void _layOut(RenderBox button, double width) => button.layout(
    BoxConstraints.tightFor(width: width, height: _buttonHeight),
    parentUsesSize: true,
  );

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
