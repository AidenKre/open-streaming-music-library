import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/features/uploads/view/uploads_measures.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';

/// 'Add files' and 'Add folder', which is there but off where no folder can be
/// picked.
class UploadAddButtons extends ConsumerWidget {
  /// Side by side across a compact page.
  const UploadAddButtons.inBody(UploadsMeasures this._measures, {super.key});

  /// At the right end of the first line of a wide page.
  const UploadAddButtons.inHeader({super.key}) : _measures = null;

  /// Null in the header.
  final UploadsMeasures? _measures;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(uploadAddingStateProvider);
    final commands = ref.watch(uploadAddingCommandsProvider);
    final buttons = [
      Button(
        label: 'Add files',
        kind: .primary,
        enabled: state.canAdd || state.isAdding,
        isBusy: state.isAdding,
        onTap: commands.pressAddFiles,
      ),
      Button(
        label: 'Add folder',
        enabled: state.canAdd && state.offersAddFolder,
        onTap: commands.pressAddFolder,
      ),
    ];
    final measures = _measures;
    if (measures == null) {
      return Padding(
        padding: EdgeInsets.only(right: context.osml.space(.xl)),
        child: Row(
          mainAxisSize: .min,
          spacing: 12,
          children: [
            for (final button in buttons)
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 150),
                child: button,
              ),
          ],
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(left: measures.left, right: measures.right),
      child: Row(
        crossAxisAlignment: .start,
        spacing: 10,
        children: [for (final button in buttons) Expanded(child: button)],
      ),
    );
  }
}
