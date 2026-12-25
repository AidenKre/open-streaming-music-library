import 'package:flutter/widgets.dart';
import 'package:frontend/features/library/library_viewmodel.dart';

/// The order of the shown list and the Downloaded chip, side by side. On a wide
/// page each has its name before it, 'Sort' and 'Filter'.
///
/// The order is a button with its label, 'Recently added', as wide for every
/// order. A press opens a menu below it at every width: under 'Sort by' the
/// orders of the tab, the present one with the tick. Where both have no room on
/// one line, the chip stands below.
class LibrarySortAndFilter extends StatelessWidget {
  const LibrarySortAndFilter(
    this.state,
    this.commands, {
    super.key,
    required this.isWide,
  });

  final LibraryState state;
  final LibraryCommands commands;
  final bool isWide;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
