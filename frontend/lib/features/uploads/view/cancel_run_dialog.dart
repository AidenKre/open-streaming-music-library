import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/ui/common/panel_while_open.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_route.dart';

/// Asks over the page whether to cancel an upload, for as long as the view
/// model does.
void openCancelRunDialog(BuildContext context, WidgetRef ref) => openPanelWhile(
  context,
  ref,
  state: uploadRunsStateProvider,
  isOpen: (runs) => runs.cancelQuestion != null,
  route: () => PanelRoute(
    area: PageFrameScope.panelAreaOf(context),
    builder: (_) => const CancelRunDialog(),
  ),
  onDismissed: ref.read(uploadRunsCommandsProvider).closeCancelQuestion,
);

/// The open question whether to cancel an upload. It follows the numbers of the
/// upload, and keeps what it said last while it closes.
class CancelRunDialog extends ConsumerStatefulWidget {
  const CancelRunDialog({super.key});

  @override
  ConsumerState<CancelRunDialog> createState() => _CancelRunDialogState();
}

class _CancelRunDialogState extends ConsumerState<CancelRunDialog> {
  CancelRunQuestion? _last;

  @override
  Widget build(BuildContext context) {
    final question = _last =
        ref.watch(
          uploadRunsStateProvider.select((runs) => runs.cancelQuestion),
        ) ??
        _last;
    if (question == null) return const SizedBox.shrink();
    final commands = ref.watch(uploadRunsCommandsProvider);
    final osml = context.osml;
    final body = osml.type(.body);
    return Dialog(
      name: question.title,
      buttons: [
        Button(label: question.closeLabel, onTap: commands.closeCancelQuestion),
        if (question.confirmLabel case final confirm?)
          Button(
            label: confirm,
            kind: .primary,
            onTap: commands.confirmCancelRun,
          ),
      ],
      child: Padding(
        padding: EdgeInsets.only(bottom: osml.space(.lg) + osml.space(.xs)),
        child: Text(
          question.text,
          style: body.copyWith(
            color: osml.color(.text),
            height: 21 / body.fontSize!,
          ),
        ),
      ),
    );
  }
}
