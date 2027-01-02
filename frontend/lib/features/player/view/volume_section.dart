import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/painted_apart.dart';
import 'package:frontend/features/player/view/volume_strip.dart';
import 'package:frontend/ui/design/focus_ring.dart';
import 'package:frontend/ui/design/key_press.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/overlay_child_place.dart';
import 'package:frontend/ui/design/percent_text.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// The volume control of the full player: a speaker sign at the right end of
/// [controls], in line with their upper 44 pixels, and a [VolumeStrip] that it
/// opens just below them.
///
/// On wide the strip lies over what is below. A mouse on the sign or the shown
/// keyboard focus opens it for as long as that stays; the mouse may go straight
/// from the sign to the strip. A press on the sign or the strip keeps it open.
/// Below the wide class only a press on the sign opens it. It is a line of its
/// own there, as wide as the section, and what follows moves down.
///
/// Another press on the sign, a press anywhere else, Escape, and the focus
/// leaving the sign close it. The press elsewhere still does what it is for;
/// Escape does nothing else.
///
/// While the strip is open and the focus is on the sign, the arrow keys, '-'
/// and '+' move the volume by 5 points. The strip itself takes no focus. The
/// volume is set in whole percent.
///
/// A screen reader finds the sign as 'Volume' and hears the percent and whether
/// the strip is open.
class VolumeSection extends ConsumerStatefulWidget {
  const VolumeSection({super.key, required this.controls});

  /// The buttons of the player, with what stands under them. They get the room
  /// that the sign leaves.
  final Widget controls;

  @override
  ConsumerState<VolumeSection> createState() => _VolumeSectionState();
}

/// What keeps the strip open.
enum _Reason { pointerOnSign, pointerOnWay, focus, press }

const _signHeight = 44.0;
const _wideSign = Size(44, _signHeight);
const _belowControls = 4.0;

class _VolumeSectionState extends ConsumerState<VolumeSection> {
  /// The strip is open while there is one.
  final _reasons = <_Reason>{};

  final _overlay = OverlayPortalController()..show();

  bool get _isOpen => _reasons.isNotEmpty;

  @override
  void initState() {
    super.initState();
    // The focus may be anywhere while a mouse has opened the strip.
    FocusManager.instance.addEarlyKeyEventHandler(_closeOnEscape);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_closeOnEscape);
    super.dispose();
  }

  KeyEventResult _closeOnEscape(KeyEvent event) {
    final isCovered = ModalRoute.of(context)?.isCurrent == false;
    if (!_isOpen || isCovered || !event.isPressOf(.escape)) {
      return KeyEventResult.ignored;
    }
    _close();
    return KeyEventResult.handled;
  }

  void _open(_Reason reason) => setState(() => _reasons.add(reason));

  void _drop(_Reason reason) => setState(() => _reasons.remove(reason));

  void _close() {
    if (_isOpen) setState(_reasons.clear);
  }

  void _signPressed() =>
      _reasons.contains(_Reason.press) ? _close() : _open(_Reason.press);

  void _focusChanged(bool hasFocus, {required bool isWide}) {
    if (!hasFocus) {
      _close();
    } else if (isWide && isFocusShown) {
      _open(_Reason.focus);
    }
  }

  double get _volume => ref.read(playerStateProvider).volume;

  void _setVolume(double volume) {
    final inPercent = (volume.clamp(0, 1) * 100).round() / 100;
    if (inPercent != _volume) {
      ref.read(playerCommandsProvider).setVolume(inPercent);
    }
  }

  void _louder() => _setVolume(_volume + volumeStep);

  void _quieter() => _setVolume(_volume - volumeStep);

  late final _keys = <ShortcutActivator, VoidCallback>{
    const SingleActivator(LogicalKeyboardKey.arrowUp): _louder,
    const SingleActivator(LogicalKeyboardKey.arrowRight): _louder,
    const CharacterActivator('+'): _louder,
    const SingleActivator(LogicalKeyboardKey.arrowDown): _quieter,
    const SingleActivator(LogicalKeyboardKey.arrowLeft): _quieter,
    const CharacterActivator('-'): _quieter,
  };

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: OsmlLayoutBuilder(
      builder: (_, layout) => layout.atLeast(.wide)
          ? OverlayPortal.overlayChildLayoutBuilder(
              controller: _overlay,
              overlayChildBuilder: (_, place) => _isOpen
                  ? _buildOverlay(place.childRect)
                  : const SizedBox.shrink(),
              child: _buildLine(isWide: true),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildLine(isWide: false),
                if (_isOpen) ...[
                  const SizedBox(height: _belowControls),
                  SizedBox(height: 40, child: _buildStrip()),
                  const SizedBox(height: 8),
                ],
              ],
            ),
    ),
  );

  Widget _buildLine({required bool isWide}) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(child: widget.controls),
      SizedBox.fromSize(
        size: isWide ? _wideSign : const Size(48, _signHeight),
        child: _buildSign(isWide: isWide),
      ),
    ],
  );

  Widget _buildSign({required bool isWide}) => TapRegion(
    groupId: this,
    onTapOutside: (_) => _close(),
    child: MouseRegion(
      onEnter: isWide ? (_) => _open(_Reason.pointerOnSign) : null,
      onExit: (_) => _drop(_Reason.pointerOnSign),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        includeSemantics: false,
        onFocusChange: (hasFocus) => _focusChanged(hasFocus, isWide: isWide),
        child: CallbackShortcuts(
          bindings: _isOpen ? _keys : const {},
          child: MergeSemantics(
            child: Stack(
              fit: StackFit.expand,
              children: [
                RoundButton(
                  sign: .speaker,
                  label: 'Volume',
                  size: isWide ? .large : .regular,
                  isOpen: _isOpen,
                  onTap: _signPressed,
                ),
                // Beside the sign, so that a drag does not paint that again.
                const PaintedApart(child: _SpokenVolume()),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _buildStrip() => TapRegion(
    groupId: this,
    child: Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => _open(_Reason.press),
      child: ExcludeFocus(child: VolumeStrip(onSet: _setVolume)),
    ),
  );

  /// The strip below [line], the place of the controls and the sign.
  Widget _buildOverlay(Rect line) {
    final strip = Rect.fromLTWH(
      line.right + 4 - 292,
      line.bottom + _belowControls,
      292,
      44,
    );
    final sign = line.topRight - Offset(_wideSign.width, 0) & _wideSign;
    return Stack(
      children: [
        Positioned.fromRect(rect: strip, child: _buildStrip()),
        // Over the strip, and lets every press through.
        Positioned.fill(
          child: ClipPath(
            clipper: _WayClipper(from: sign, to: strip),
            child: MouseRegion(
              opaque: false,
              hitTestBehavior: HitTestBehavior.translucent,
              onEnter: (_) => _open(_Reason.pointerOnWay),
              onExit: (_) => _drop(_Reason.pointerOnWay),
            ),
          ),
        ),
      ],
    );
  }
}

/// The percent, for a screen reader alone.
class _SpokenVolume extends ConsumerWidget {
  const _SpokenVolume();

  @override
  Widget build(BuildContext context, WidgetRef ref) => Semantics(
    value: percentText(
      ref.watch(playerStateProvider.select((player) => player.volume)),
    ),
  );
}

/// Cuts out [from], [to] below it, and every straight way from one to the
/// other.
class _WayClipper extends CustomClipper<Path> {
  const _WayClipper({required this.from, required this.to});

  final Rect from;
  final Rect to;

  @override
  Path getClip(Size size) => Path()
    ..addPolygon([
      from.topLeft,
      from.topRight,
      to.topRight,
      to.bottomRight,
      to.bottomLeft,
      to.topLeft,
    ], true);

  @override
  bool shouldReclip(_WayClipper old) => from != old.from || to != old.to;
}
