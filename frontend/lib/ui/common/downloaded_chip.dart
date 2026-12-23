import 'package:flutter/widgets.dart';

import 'package:frontend/ui/design/chip.dart';

/// Narrows a list to what is on this device: a chip named 'Downloaded'.
///
/// It shows what [isOn] says, and a press only reports: whoever holds the
/// filter changes it.
class DownloadedChip extends StatelessWidget {
  const DownloadedChip({super.key, required this.isOn, required this.onTap});

  /// Whether the list is narrowed.
  final bool isOn;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) =>
      Chip(label: 'Downloaded', isChosen: isOn, onTap: onTap);
}
