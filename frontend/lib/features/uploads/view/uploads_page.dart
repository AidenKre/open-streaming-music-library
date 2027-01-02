import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/features/uploads/view/cancel_run_dialog.dart';
import 'package:frontend/features/uploads/view/upload_add_buttons.dart';
import 'package:frontend/features/uploads/view/upload_filter_row.dart';
import 'package:frontend/features/uploads/view/upload_folder_sheet.dart';
import 'package:frontend/features/uploads/view/upload_notes.dart';
import 'package:frontend/features/uploads/view/upload_panels.dart';
import 'package:frontend/features/uploads/view/upload_rows_list.dart';
import 'package:frontend/features/uploads/view/upload_storage_card.dart';
import 'package:frontend/features/uploads/view/uploads_measures.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/upload_list_text.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/pulled_up.dart';

/// The page of the uploads: 'Add files' and 'Add folder', the chips that choose
/// a list by its state, the switch 'Import without review', and the files under
/// the chosen chip.
///
/// Each upload as a whole stands in a panel, and the storage limit in a card:
/// right of the list on a wide page, and before and after its rows on a compact
/// one. The question about a folder lies over the page.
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
    _commands = ref.read(uploadsCommandsProvider);
    // One that was asked while the page was away.
    _afterFrame(() {
      if (ref.read(uploadAddingStateProvider).question != null) {
        openFolderSheet(context, ref);
      }
    });
  }

  /// A hidden tab keeps the page, and so does a page opened over it, also one
  /// above the tabs. All stop its tickers, as an open panel does.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _commands.setPageVisible(
      this,
      isVisible: TickerMode.valuesOf(context).enabled,
    );
  }

  /// A panel that is opened while the page is being built does not get the
  /// keyboard, and Escape would not reach it.
  void _afterFrame(VoidCallback open) => WidgetsBinding.instance
    ..addPostFrameCallback((_) {
      if (mounted) open();
    })
    ..ensureVisualUpdate();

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
        if (isAsked) _afterFrame(() => openCancelRunDialog(context, ref));
      },
    );
    ref.listen(
      uploadAddingStateProvider.select((adding) => adding.question != null),
      (_, isAsked) {
        if (isAsked) _afterFrame(() => openFolderSheet(context, ref));
      },
    );
    final state = ref.watch(uploadsStateProvider);
    final hasUploads =
        ref.watch(
          uploadRunsStateProvider.select(
            (uploads) =>
                uploads.runs.isNotEmpty ||
                uploads.otherDeviceUploads.isNotEmpty,
          ),
        ) ||
        ref.watch(
          uploadAddingStateProvider.select(
            (adding) => adding.folderReadText != null,
          ),
        );
    return OsmlLayoutBuilder(
      builder: (_, layout) => LayoutBuilder(
        builder: (context, room) => PageTemplate(
          _specOf(
            context,
            state,
            UploadsMeasures.of(layout, width: room.maxWidth),
            hasUploads: hasUploads,
          ),
        ),
      ),
    );
  }

  PageSpec _specOf(
    BuildContext context,
    UploadsState state,
    UploadsMeasures measures, {
    required bool hasUploads,
  }) => PageSpec(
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
            ],
          ),
        ),
      ),
      ..._belowHead(context, state, measures, hasUploads: hasUploads),
    ],
  );

  List<Widget> _belowHead(
    BuildContext context,
    UploadsState state,
    UploadsMeasures measures, {
    required bool hasUploads,
  }) {
    final canUseServer = state.offReason == null;
    final isColumn = measures.isWide && (hasUploads || state.storage != null);
    final inList = isColumn ? measures.besideColumn : measures;
    final list = [
      SliverToBoxAdapter(
        child: ImportSwitchRow(
          margin: EdgeInsets.only(
            left: inList.left + context.osml.space(.xs),
            right: inList.switchRight,
          ),
        ),
      ),
      if (hasUploads && !measures.isWide)
        SliverPadding(
          padding: const EdgeInsets.only(
            left: UploadsMeasures.panelSides,
            right: UploadsMeasures.panelSides,
            bottom: UploadsMeasures.betweenCards,
          ),
          sliver: SliverToBoxAdapter(
            child: UploadPanels(measures: measures, canUseServer: canUseServer),
          ),
        ),
      if (!_hasNothingToList(state, hasUploads: hasUploads))
        _rows(state, inList),
    ];
    if (isColumn) {
      return [
        SliverCrossAxisGroup(
          slivers: [
            SliverCrossAxisExpanded(
              flex: 1,
              sliver: SliverMainAxisGroup(slivers: list),
            ),
            SliverConstrainedCrossAxis(
              maxExtent: measures.columnWidth,
              sliver: _column(state, measures, canUseServer: canUseServer),
            ),
          ],
        ),
      ];
    }
    return [
      ...list,
      if (!measures.isWide)
        SliverToBoxAdapter(
          child: UploadLimits(
            state.storage,
            measures: measures,
            canUseServer: canUseServer,
          ),
        ),
    ];
  }

  /// Where an upload stands on the page, that no file is listed says nothing.
  static bool _hasNothingToList(
    UploadsState state, {
    required bool hasUploads,
  }) =>
      hasUploads &&
      state.status is EmptyStatus &&
      state.filter == UploadFilter.all;

  Widget _rows(UploadsState state, UploadsMeasures measures) => PageState(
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
  );

  static Widget _column(
    UploadsState state,
    UploadsMeasures measures, {
    required bool canUseServer,
  }) => SliverPadding(
    padding: EdgeInsets.only(
      top: UploadsMeasures.aboveColumn,
      right: measures.right,
    ),
    sliver: SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: .stretch,
        spacing: 8,
        children: [
          UploadPanels(measures: measures, canUseServer: canUseServer),
          if (state.storage case final storage?)
            UploadStorageCard(storage, isWide: true),
        ],
      ),
    ),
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
