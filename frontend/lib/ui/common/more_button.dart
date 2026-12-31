import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/menu.dart';

/// '...', which opens the menu of what a page is about.
class MoreButton extends StatelessWidget {
  const MoreButton({super.key, required this.onTap});

  static const width = 50.0;

  /// Is given where the button stands on the screen.
  final ValueChanged<Rect> onTap;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    child: Builder(
      builder: (context) => Button.signOnly(
        sign: .more,
        label: 'More actions',
        onTap: () => onTap(menuAnchorOf(context)),
      ),
    ),
  );
}
