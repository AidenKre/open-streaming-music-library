import 'dart:async';

import 'package:flutter/widgets.dart';

import 'button.dart';
import 'cut_paper.dart';
import 'notice_lines.dart';
import 'osml_theme.dart';
import 'sign.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';
import 'typed_frame.dart';
import 'under_print.dart';

/// The button of a [Toast], such as 'Undo' with [OsmlSign.undo]. [onTap] runs
/// at most once.
typedef ToastButton = ({String label, OsmlSign? sign, VoidCallback onTap});

/// A short message over the page that goes by itself: a [title], a second line
/// and a button.
///
/// It stays 4 seconds, or 8 with an [action], and twice as long while the
/// system asks for accessible navigation, as it does with a screen reader on.
/// While a mouse is over it or the keyboard focus is in it, its time stands
/// still, and it goes on from there afterwards. Neither a rebuild nor reduced
/// motion changes the time.
///
/// The parent shows one toast at a time, each under a [key] of its own. One
/// with another key takes the place of the one shown: it has a time of its own,
/// and [onEnd] of the first is not called any more.
///
/// It is as wide as its parent makes it and 58 pixels high, with the lines in
/// the middle of the height, a [title] alone too. A text that is too long goes
/// on in more lines, and the toast grows. Narrower than 380 pixels it has a
/// slightly smaller [title]. It is a cut paper in [OsmlColor.panelAlt] in a
/// closed frame in [OsmlColor.firstInk], with a hatched print in that ink out
/// of register under it and a soft shadow. A press on it does not reach what is
/// behind.
///
/// A screen reader announces the [title] and the [detail] when it appears, also
/// when the toast before it said the same.
class Toast extends StatefulWidget {
  const Toast({
    required Key super.key,
    required this.title,
    this.detail,
    this.action,
    required this.onEnd,
  }) : assert(title != '', 'A toast needs a title.');

  final String title;

  /// The line under [title]; null when there is none.
  final String? detail;

  /// A small [Button] at the right end; null when there is none.
  final ToastButton? action;

  /// Called once, when the time is over or the button is pressed. The parent
  /// then takes the toast away. After a press it is called before the callback
  /// of the button, so a toast which that one shows stays.
  final VoidCallback onEnd;

  @override
  State<Toast> createState() => _ToastState();
}

class _ToastState extends State<Toast> {
  static const _step = Duration(milliseconds: 100);

  /// Runs while the time does.
  Timer? _steps;
  Duration _passed = Duration.zero;
  bool _hasEnded = false;

  bool _isHovered = false;
  bool _hasFocus = false;
  bool _isReadAloud = false;

  @override
  void initState() {
    super.initState();
    _runOrHold();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isReadAloud = MediaQuery.accessibleNavigationOf(context);
  }

  @override
  void dispose() {
    _steps?.cancel();
    super.dispose();
  }

  Duration get _time =>
      Duration(seconds: widget.action == null ? 4 : 8) * (_isReadAloud ? 2 : 1);

  void _runOrHold() {
    if (_hasEnded || _isHovered || _hasFocus) {
      _steps?.cancel();
      _steps = null;
    } else {
      _steps ??= Timer.periodic(_step, (_) {
        _passed += _step;
        if (_passed >= _time) _end();
      });
    }
  }

  void _setHovered(bool isHovered) {
    _isHovered = isHovered;
    _runOrHold();
  }

  void _setFocus(bool hasFocus) {
    _hasFocus = hasFocus;
    _runOrHold();
  }

  void _end() {
    _hasEnded = true;
    _runOrHold();
    widget.onEnd();
  }

  void _press(ToastButton action) {
    if (_hasEnded) return;
    _end();
    action.onTap();
  }

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: MouseRegion(
      onEnter: (_) => _setHovered(true),
      onExit: (_) => _setHovered(false),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        includeSemantics: false,
        onFocusChange: _setFocus,
        child: _ToastPaper(
          child: LayoutBuilder(
            builder: (context, constraints) =>
                _content(context, isNarrow: constraints.maxWidth < 380),
          ),
        ),
      ),
    ),
  );

  Widget _content(BuildContext context, {required bool isNarrow}) {
    final action = widget.action;
    final space = context.osml.space;
    return Row(
      children: [
        Expanded(
          child: NoticeLines(
            title: widget.title,
            titleStyle: TextStyle(
              fontSize: isNarrow ? 13.3 : null,
              fontWeight: const FontWeight(560),
            ),
            detail: widget.detail,
            isAnnounced: true,
            left: 16,
            right: action == null ? 16 : space(.md),
          ),
        ),
        if (action != null)
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: Button(
              label: action.label,
              size: .small,
              sign: action.sign,
              onTap: () => _press(action),
            ),
          ),
      ],
    );
  }
}

/// The paper of a toast under [child], in its frame and over its second print.
class _ToastPaper extends StatelessWidget {
  const _ToastPaper({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final color = context.osml.color;
    return CustomPaint(
      painter: _UnderPrintPainter(
        shadow: color(.shadow),
        hatchInk: color(.firstInk).withValues(alpha: 0.5),
      ),
      child: CustomPaint(
        painter: CutPaperPainter(
          color: color(.panelAlt),
          cut: (seed: 63, amplitude: 1),
        ),
        foregroundPainter: _FramePainter(
          ink: color(.firstInk).withValues(alpha: 0.8),
        ),
        child: child,
      ),
    );
  }
}

class _UnderPrintPainter extends CustomPainter {
  const _UnderPrintPainter({required this.shadow, required this.hatchInk});

  final Color shadow;
  final Color hatchInk;

  @override
  void paint(Canvas canvas, Size size) => paintUnderSheet(
    canvas,
    Offset.zero & size,
    lift: (drop: 4, blur: 12, slip: 5),
    shadow: shadow,
    hatchInk: hatchInk,
  );

  @override
  bool shouldRepaint(_UnderPrintPainter old) =>
      shadow != old.shadow || hatchInk != old.hatchInk;
}

class _FramePainter extends CustomPainter {
  const _FramePainter({required this.ink});

  final Color ink;

  @override
  void paint(Canvas canvas, Size size) => paintFrame(
    canvas,
    Offset.zero & size,
    marks: .closed,
    ink: ink,
    seed: 64,
  );

  @override
  bool shouldRepaint(_FramePainter old) => ink != old.ink;
}
