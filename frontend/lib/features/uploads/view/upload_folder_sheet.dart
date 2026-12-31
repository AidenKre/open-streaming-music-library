import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/features/uploads/view/upload_filter_row.dart';
import 'package:frontend/ui/common/panel_while_open.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/sheet.dart';
import 'package:frontend/ui/design/sign.dart';

/// Asks over the page whether to upload the folder that was read, for as long
/// as the view model does. Every way out of it but Upload is Cancel.
void openFolderSheet(BuildContext context, WidgetRef ref) => openPanelWhile(
  context,
  ref,
  state: uploadAddingStateProvider,
  isOpen: (adding) => adding.question != null,
  route: () => PanelRoute(
    area: PageFrameScope.panelAreaOf(context),
    builder: (_) => const FolderSheet(),
  ),
  onDismissed: ref.read(uploadAddingCommandsProvider).cancelFolder,
);

/// The open question about a folder. It keeps what it said last while it
/// closes.
class FolderSheet extends ConsumerStatefulWidget {
  const FolderSheet({super.key});

  @override
  ConsumerState<FolderSheet> createState() => _FolderSheetState();
}

class _FolderSheetState extends ConsumerState<FolderSheet> {
  FolderQuestion? _last;

  @override
  Widget build(BuildContext context) {
    final question = _last =
        ref.watch(
          uploadAddingStateProvider.select((adding) => adding.question),
        ) ??
        _last;
    if (question == null) return const SizedBox.shrink();
    final commands = ref.watch(uploadAddingCommandsProvider);
    final another = question.anotherFolderText;
    final osml = context.osml;
    return Sheet(
      name: question.foundText,
      width: .medium,
      aboveButtons: osml.space(.lg),
      buttons: [
        Button(label: 'Cancel', onTap: commands.cancelFolder),
        Button(
          label: another == null ? 'Upload' : 'Upload as new',
          kind: .primary,
          onTap: commands.confirmFolder,
        ),
      ],
      child: Column(
        mainAxisSize: .min,
        crossAxisAlignment: .stretch,
        spacing: osml.space(.xs),
        children: [
          if (another != null) _Line((text: another, isProblem: true)),
          for (final line in question.leftOutLines) _Line(line),
          Padding(
            padding: EdgeInsets.only(top: osml.space(.md)),
            child: const ImportSwitchRow(),
          ),
        ],
      ),
    );
  }
}

/// One thing to know before the answer, with a mark before one that is a
/// problem.
class _Line extends StatelessWidget {
  const _Line(this.line);

  final FolderLine line;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final body = osml.type(.body);
    return Row(
      crossAxisAlignment: .start,
      children: [
        SizedBox(
          width: 32,
          child: line.isProblem
              ? const Align(
                  alignment: Alignment(-0.2, -1),
                  heightFactor: 1,
                  child: Sign(.attention, label: 'Warning', ink: .warning),
                )
              : null,
        ),
        Expanded(
          child: Text(
            line.text,
            style: body.copyWith(
              color: osml.color(line.isProblem ? .text : .textMuted),
              height: 20 / body.fontSize!,
            ),
          ),
        ),
      ],
    );
  }
}
