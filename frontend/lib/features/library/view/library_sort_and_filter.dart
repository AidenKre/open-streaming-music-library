import 'package:flutter/widgets.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/ui/common/downloaded_chip.dart';
import 'package:frontend/ui/common/order_button.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The order of the shown list and the Downloaded chip, side by side. On a wide
/// page each has its name before it, 'Sort' and 'Filter'.
///
/// Where both have no room on one line, the chip stands below.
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
  Widget build(BuildContext context) {
    final order = OrderButton(
      sorts: state.sorts,
      chosen: state.sort,
      isWide: isWide,
      onChosen: commands.chooseSort,
    );
    final chip = DownloadedChip(
      isOn: state.isDownloadedOnly,
      onTap: commands.pressDownloaded,
    );
    return OsmlTextScaleCap(
      child: Wrap(
        spacing: isWide ? 26 : 12,
        runSpacing: 4,
        crossAxisAlignment: .center,
        children: [
          if (isWide) ...[
            NamedControl.order(order),
            NamedControl('Filter', nameWidth: 64, child: chip),
          ] else ...[
            order,
            chip,
          ],
        ],
      ),
    );
  }
}
