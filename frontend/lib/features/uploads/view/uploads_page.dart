import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/features/uploads/view/cancel_run_dialog.dart';
import 'package:frontend/features/uploads/view/upload_add_buttons.dart';
import 'package:frontend/features/uploads/view/upload_filter_row.dart';
import 'package:frontend/features/uploads/view/upload_notes.dart';
import 'package:frontend/features/uploads/view/upload_rows_list.dart';
import 'package:frontend/features/uploads/view/uploads_measures.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/upload_list_text.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/pulled_up.dart';

/// The page of the uploads: 'Add files' and 'Add folder', the chips that choose
/// a list by its state, the switch 'Import without review', and the files under
/// the chosen chip.
///
/// Under the title stand how many files there are, on compact only, and that
/// the app has to stay open, as long as files upload. Why something is off, and
/// the last message about an action, stand before the chips.
class UploadsPage extends ConsumerStatefulWidget {
  const UploadsPage({super.key});

  @override
  ConsumerState<UploadsPage> createState() => _UploadsPageState();
}

class _UploadsPageState extends ConsumerState<UploadsPage> {
  late final UploadsCommands _commands;

  @override
  void initState() {
    super.initState();
    _commands = ref.read(uploadsCommandsProvider)
      ..setPageVisible(this, isVisible: true);
  }

  @override
  void dispose() {
    _commands.setPageVisible(this, isVisible: false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      uploadRunsStateProvider.select((runs) => runs.cancelQuestion != null),
      (_, isAsked) {
        if (isAsked) openCancelRunDialog(context, ref);
      },
    );
    final state = ref.watch(uploadsStateProvider);
    return OsmlLayoutBuilder(
      builder: (_, layout) => LayoutBuilder(
        builder: (_, room) => PageTemplate(
          _specOf(state, UploadsMeasures.of(layout, width: room.maxWidth)),
        ),
      ),
    );
  }

  PageSpec _specOf(UploadsState state, UploadsMeasures measures) => PageSpec(
    title: PageTitle(
      'Uploads',
      lineBelow: _linesBelowTitle(state, isWide: measures.isWide),
    ),
    exit: .back,
    headerButtons: [if (measures.isWide) const UploadAddButtons.inHeader()],
    listValue: state.filter,
    awaitsList: switch (state.status) {
      LoadingStatus() || ErrorStatus() => true,
      EmptyStatus() || ReadyStatus() => false,
    },
    body: [
      SliverToBoxAdapter(
        child: PulledUp(
          by: measures.isWide ? 8 : 0,
          child: Column(
            crossAxisAlignment: .stretch,
            children: [
              if (!measures.isWide) UploadAddButtons.inBody(measures),
              UploadNotes(state, measures: measures),
              if (state.chips.any((chip) => chip.count > 0))
                UploadFilterRow(
                  state.chips,
                  measures: measures,
                  onChosen: _commands.chooseFilter,
                ),
              ImportSwitchRow(measures: measures),
            ],
          ),
        ),
      ),
      PageState(
        status: state.status,
        loading: const LoadingLook(shape: .rows),
        // The state has no action.
        onAction: (_) {},
        onTryAgain: _commands.pressTryAgain,
        slivers: [
          UploadRowsList(
            filter: state.filter,
            count: state.rowCount ?? 0,
            measures: measures,
          ),
        ],
      ),
    ],
  );

  static String? _linesBelowTitle(UploadsState state, {required bool isWide}) {
    final all = state.chips
        .where((chip) => chip.filter == UploadFilter.all)
        .firstOrNull;
    final lines = [
      if (all != null && !isWide) countText(all.count, '1 file', 'files'),
      if (state.isUploading) keepAppOpenText,
    ];
    return lines.isEmpty ? null : lines.join('\n');
  }
}
