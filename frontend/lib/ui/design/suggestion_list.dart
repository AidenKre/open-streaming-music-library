import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'field_suggestions.dart';
import 'focus_ring.dart';
import 'menu_line.dart';
import 'menu_paper.dart';
import 'osml_theme.dart';
import 'pressable.dart';
import 'pressed_ground.dart';
import 'tokens.dart';
import 'typed_frame.dart';
import 'window_margins.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// The open [suggestions] below each other on a piece of paper, over the whole
/// window. It stands below [frame] and is as wide with its marks, or above it
/// where it has no room below and more above.
class SuggestionList extends StatelessWidget {
  const SuggestionList(this.suggestions, {super.key, required this.frame});

  final FieldSuggestions suggestions;

  /// That of the field, in the window.
  final Rect frame;

  @override
  Widget build(BuildContext context) {
    final names = suggestions.open;
    return CustomSingleChildLayout(
      delegate: _AtFrame(
        // So that it covers the marks of the fields behind it too.
        EdgeInsets.symmetric(
          horizontal: frameMarksReach.left,
        ).inflateRect(frame),
        margins:
            windowMargins(MediaQuery.of(context)) +
            const EdgeInsets.symmetric(vertical: 8),
      ),
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        liveRegion: true,
        label: '${names.length} suggestion${names.length == 1 ? '' : 's'}',
        child: MenuPaper(
          // Other names start at the top, and a press does not pass on to them.
          key: ValueKey(names.join('\n')),
          seed: 91,
          padding: frameMarksReach,
          child: Column(
            crossAxisAlignment: .stretch,
            children: [
              for (final name in names)
                _Suggestion(
                  name,
                  isMarked: name == suggestions.marked,
                  onTap: () => suggestions.choose(name),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One suggestion. It scrolls into view when it is marked, and when the list
/// comes back into sight with it.
class _Suggestion extends StatefulWidget {
  const _Suggestion(this.name, {required this.isMarked, required this.onTap});

  final String name;
  final bool isMarked;
  final VoidCallback onTap;

  @override
  State<_Suggestion> createState() => _SuggestionState();
}

class _SuggestionState extends State<_Suggestion> {
  @override
  void initState() {
    super.initState();
    if (widget.isMarked) _scrollIntoViewSoon();
  }

  @override
  void didUpdateWidget(_Suggestion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isMarked && !oldWidget.isMarked) _scrollIntoViewSoon();
  }

  void _scrollIntoViewSoon() =>
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollIntoView());

  void _scrollIntoView() {
    if (!mounted) return;
    // [Scrollable.ensureVisible] would scroll the page too.
    final list = Scrollable.of(context).position;
    for (final policy in const [
      ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    ]) {
      unawaited(
        list.ensureVisible(
          context.findRenderObject()!,
          alignmentPolicy: policy,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: widget.onTap,
    builder: (context, states) {
      final isHot = widget.isMarked || states.contains(WidgetState.hovered);
      return Semantics(
        button: true,
        selected: widget.isMarked,
        label: widget.name,
        excludeSemantics: true,
        child: Padding(
          padding: const .symmetric(horizontal: 7, vertical: 3),
          child: FocusRing(
            isShown: widget.isMarked,
            child: HotGround(
              isHot: isHot,
              child: PressedGround(
                isPressed: states.contains(WidgetState.pressed),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 38),
                  padding: const .symmetric(horizontal: 9, vertical: 6),
                  alignment: .centerLeft,
                  child: Text(
                    widget.name,
                    style: context.osml
                        .type(.body)
                        .copyWith(
                          color: context.osml.color(.text),
                          fontWeight: isHot ? OsmlWeight.strong : null,
                        ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _AtFrame extends SingleChildLayoutDelegate {
  const _AtFrame(this.frame, {required this.margins});

  final Rect frame;

  /// What it keeps clear of at the edges of the window.
  final EdgeInsets margins;

  static const _toFrame = 8.0;

  double _roomAbove() => math.max(0, frame.top - _toFrame - margins.top);

  double _roomBelow(double windowHeight) =>
      math.max(0, windowHeight - margins.bottom - frame.bottom - _toFrame);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        minWidth: frame.width,
        maxWidth: frame.width,
        maxHeight: math.max(_roomAbove(), _roomBelow(constraints.maxHeight)),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset(
    frame.left,
    childSize.height <= _roomBelow(size.height)
        ? frame.bottom + _toFrame
        : frame.top - _toFrame - childSize.height,
  );

  @override
  bool shouldRelayout(_AtFrame old) =>
      frame != old.frame || margins != old.margins;
}
