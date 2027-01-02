import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/features/uploads/view/uploads_measures.dart';
import 'package:frontend/models/upload_list_text.dart';
import 'package:frontend/ui/design/notice_banner.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/reason_line.dart';

/// Why something on the page is off, what the server has still to check, and
/// the last message about an action.
class UploadNotes extends ConsumerWidget {
  const UploadNotes(this.state, {super.key, required this.measures});

  final UploadsState state;
  final UploadsMeasures measures;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final offersAddFolder = ref.watch(
      uploadAddingStateProvider.select((adding) => adding.offersAddFolder),
    );
    final notice = ref.watch(uploadsNoticeProvider);
    final lines = [
      ?state.offReason,
      if (!offersAddFolder) foldersOnComputerText,
      ...state.waitingLines,
    ];
    if (lines.isEmpty && notice == null) return const SizedBox.shrink();
    final gap = context.osml.space(.sm);
    final inset = context.osml.space(.xs);
    return Padding(
      padding: EdgeInsets.only(
        left: measures.left,
        right: measures.right,
        bottom: measures.isWide ? gap : 0,
      ),
      child: Column(
        crossAxisAlignment: .stretch,
        children: [
          for (final line in lines)
            Padding(
              padding: EdgeInsets.only(left: inset, right: inset, top: gap),
              child: ReasonLine(line),
            ),
          if (notice != null)
            Padding(
              padding: EdgeInsets.only(top: gap),
              child: NoticeBanner(
                severity: .info,
                title: notice.title,
                detail: notice.lines.isEmpty ? null : notice.lines.join('\n'),
                onDismiss: ref
                    .watch(uploadsNoticeCommandsProvider)
                    .dismissNotice,
              ),
            ),
        ],
      ),
    );
  }
}
