import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/design/focus_ring.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/smudge.dart';
import 'package:frontend/ui/design/tape.dart';
import 'package:frontend/ui/design/torn_sheet.dart';

import 'error_card_content.dart';
import 'smudged_column.dart';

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
      return SmudgedColumn(
        smudges: isWide ? _smudges : const [],
        child: Padding(
          padding: EdgeInsets.only(top: isWide ? 160 : 68, bottom: 24),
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
class _FocusableSheet extends StatelessWidget {
  const _FocusableSheet({required this.builder});

  /// Gets whether the focus is on the sheet or on a part of it.
  final Widget Function(bool hasFocus) builder;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    child: Focus(
      child: Tape.onSheet(
        ink: .error,
        child: KeyboardFocusRing(
          builder: (_, focus) => GestureDetector(
            behavior: .opaque,
            excludeFromSemantics: true,
            onTap: focus.requestFocus,
            child: TornSheet.failure(child: builder(focus.hasFocus)),
          ),
        ),
      ),
    ),
  );
}
