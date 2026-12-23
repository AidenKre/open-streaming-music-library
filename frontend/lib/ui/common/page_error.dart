import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/design/focus_ring.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/smudge.dart';
import 'package:frontend/ui/design/tape.dart';
import 'package:frontend/ui/design/torn_sheet.dart';

import 'error_card_content.dart';

/// A page that could not load, as `PageState` describes it.
class PageError extends StatelessWidget {
  const PageError({
    super.key,
    required this.status,
    required this.onAction,
    required this.onTryAgain,
  });

  final ErrorStatus status;
  final ValueChanged<PageAction> onAction;
  final VoidCallback onTryAgain;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) {
      final isWide = layout.atLeast(.wide);
      return Stack(
        children: [
          if (isWide) ..._smudges,
          Align(
            alignment: .topCenter,
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600 + 2 * 16),
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, isWide ? 160 : 68, 16, 24),
                child: _FocusableSheet(
                  builder: (hasFocus) => ErrorCardContent(
                    status: status,
                    isRoomy: layout.atLeast(.medium),
                    scrollsTitle: hasFocus,
                    onAction: onAction,
                    onTryAgain: onTryAgain,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );

  static const _smudges = [
    Positioned(
      left: 100,
      top: 80,
      width: 200,
      height: 200,
      child: Smudge(strokes: .slanted, place: Offset(200, 240)),
    ),
    Positioned(
      right: 120,
      bottom: 58,
      width: 240,
      height: 240,
      child: Smudge(place: Offset(1040, 560), seed: -2),
    ),
  ];
}

/// The taped sheet of an error, which takes the focus so that its title can be
/// read. It does nothing when it is pressed, so it is no button.
class _FocusableSheet extends StatefulWidget {
  const _FocusableSheet({required this.builder});

  /// Gets whether the focus is on the sheet or on a part of it.
  final Widget Function(bool hasFocus) builder;

  @override
  State<_FocusableSheet> createState() => _FocusableSheetState();
}

class _FocusableSheetState extends State<_FocusableSheet> {
  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_highlightModeChanged);
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_highlightModeChanged);
    super.dispose();
  }

  void _highlightModeChanged(FocusHighlightMode _) => setState(() {});

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    child: Focus(child: Builder(builder: _buildSheet)),
  );

  /// [context] is below the [Focus], so this runs again when the focus moves.
  Widget _buildSheet(BuildContext context) {
    final focus = Focus.of(context);
    return GestureDetector(
      excludeFromSemantics: true,
      onTap: focus.requestFocus,
      child: Tape.onSheet(
        ink: .error,
        child: FocusRing(
          isShown: focus.hasPrimaryFocus && isFocusShown,
          child: TornSheet.failure(child: widget.builder(focus.hasFocus)),
        ),
      ),
    );
  }
}
