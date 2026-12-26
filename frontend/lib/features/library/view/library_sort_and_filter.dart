import 'package:flutter/widgets.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/ui/common/downloaded_chip.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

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
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: Builder(
      builder: (context) {
        final scale = textScaleOf(context);
        final order = SizedBox(
          width: (isWide ? 196 : 168) * scale,
          child: _OrderButton(state, onChosen: commands.chooseSort),
        );
        final chip = DownloadedChip(
          isOn: state.isDownloadedOnly,
          onTap: commands.pressDownloaded,
        );
        return Wrap(
          spacing: isWide ? 26 : 12,
          runSpacing: 4,
          crossAxisAlignment: .center,
          children: [
            if (isWide) ...[
              _Named('Sort', nameWidth: 52 * scale, child: order),
              _Named('Filter', nameWidth: 64 * scale, child: chip),
            ] else ...[
              order,
              chip,
            ],
          ],
        );
      },
    ),
  );
}

/// The order of the list as a button that opens the menu of all its orders.
class _OrderButton extends StatelessWidget {
  const _OrderButton(this.state, {required this.onChosen});

  final LibraryState state;
  final ValueChanged<LibrarySort> onChosen;

  static const _menuName = 'Sort by';

  @override
  Widget build(BuildContext context) => Button(
    label: state.sorts.firstWhere((option) => option.sort == state.sort).label,
    opensMenu: true,
    onTap: () => showMenu(
      context,
      anchor: menuAnchorOf(context),
      builder: (_) => Menu(
        name: _menuName,
        width: .narrow,
        items: [
          const MenuCaption(_menuName),
          for (final (:sort, :label) in state.sorts)
            MenuChoice(
              label: label,
              isChosen: sort == state.sort,
              onTap: () => onChosen(sort),
            ),
        ],
      ),
    ),
  );
}

/// [child] with its [name] before it, which has [nameWidth] pixels of room.
class _Named extends StatelessWidget {
  const _Named(this.name, {required this.nameWidth, required this.child});

  final String name;
  final double nameWidth;
  final Widget child;

  /// Twice how far below the middle of the line the name stands.
  static const _belowMiddle = 5.0;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: .min,
    children: [
      Container(
        width: nameWidth,
        padding: EdgeInsets.only(
          left: context.osml.space(.xxs),
          top: _belowMiddle,
        ),
        child: SpacedCapitals(name, ink: .textMuted),
      ),
      Flexible(child: child),
    ],
  );
}
