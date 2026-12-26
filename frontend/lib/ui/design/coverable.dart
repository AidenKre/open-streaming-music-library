import 'package:flutter/widgets.dart';

import 'state_after_build.dart';

/// For a state whose part a panel can cover: while that is so, a screen reader
/// does not find the part and the keyboard focus does not go into it.
mixin Coverable<W extends StatefulWidget> on StateAfterBuild<W> {
  /// Whether the part is covered, as this was last built.
  late bool isCovered;

  /// Around all in the part that takes the focus.
  final _focus = FocusNode(debugLabel: 'Coverable');

  /// Whether [followed] says now that the part is covered.
  bool get isCoveredNow;

  @override
  @mustCallSuper
  void takeFollowed() => isCovered = isCoveredNow;

  /// A route that closes gives the focus back at once, before this is built
  /// again, so the part can take it from now on. A route that opens has the
  /// focus by the next build; were the part closed to it earlier, what had it
  /// there would be forgotten.
  @override
  void followedChanged() {
    if (!isCoveredNow) _focus.descendantsAreFocusable = true;
    super.followedChanged();
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  /// [child], the part.
  Widget buildCoverable(Widget child) => ExcludeSemantics(
    excluding: isCovered,
    child: Focus(
      focusNode: _focus,
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      descendantsAreFocusable: !isCovered,
      child: child,
    ),
  );
}
