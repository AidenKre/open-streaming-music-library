import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/manage_library/manage_library_viewmodel.dart';
import 'package:frontend/features/manage_library/view/manage_library_head.dart';
import 'package:frontend/features/manage_library/view/manage_library_rows.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/common/select_bar.dart';
import 'package:frontend/ui/design/head_above_list.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/toner_patch.dart';

/// The page that lists every track of the library, to pick those to be deleted
/// from the server.
///
/// The line under the title says whether the server lets this device delete
/// tracks, with Check again where asking once more can help. The search, the
/// order and 'Deletion history' follow, and then the rows, each with a tick
/// box, the size of the file on the server and the length.
///
/// While a track is picked, a [SelectBar] stands in the bottom slot of the
/// page. Its Review deletion is off, and it says why, while the server cannot
/// delete. The history opens at any time.
class ManageLibraryPage extends ConsumerWidget {
  const ManageLibraryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(manageLibraryStateProvider);
    final commands = ref.watch(manageLibraryCommandsProvider);
    return OsmlLayoutBuilder(
      builder: (_, layout) =>
          PageTemplate(_specOf(state, commands, isWide: layout.atLeast(.wide))),
    );
  }

  PageSpec _specOf(
    ManageLibraryState state,
    ManageLibraryCommands commands, {
    required bool isWide,
  }) {
    final head = ManageLibraryHead(state, commands, isWide: isWide);
    return PageSpec(
      title: PageTitle(
        'Manage library',
        lineBelow: isWide ? null : state.deletionText,
      ),
      tonerPatch: isWide ? const TonerPatch() : null,
      exit: .back,
      tools: isWide
          ? null
          : PageTools(search: head.search, sort: head.orderAndHistory),
      bottomSlot: state.pickedCount == 0
          ? null
          : _selectBar(state, commands, isWide: isWide),
      listValue: (state.sort, state.searchText),
      awaitsList: switch (state.status) {
        LoadingStatus() || ErrorStatus() => true,
        EmptyStatus() || ReadyStatus() => false,
      },
      body: [
        HeadAboveList(child: head),
        PageState(
          status: state.status,
          loading: const LoadingLook(shape: .rows),
          // No state of the page has an action.
          onAction: (_) {},
          onTryAgain: commands.pressTryAgain,
          slivers: [
            ManageLibraryRows(state, commands, isWide: isWide),
            ListEnd(
              status: state.moreStatus,
              onTryAgain: commands.pressTryAgain,
            ),
          ],
        ),
      ],
    );
  }

  static SelectBar _selectBar(
    ManageLibraryState state,
    ManageLibraryCommands commands, {
    required bool isWide,
  }) => SelectBar(
    count: state.pickedCount,
    secondLine: joinKnownFacts([
      if (state.pickedLength case final length?) formatTrackTime(length),
      if (state.pickedBytes case final bytes?)
        // A phone has no room for more.
        isWide
            ? '${formatBytesBriefly(bytes)} on the server'
            : formatBytesBriefly(bytes),
    ], separator: RowWords.betweenFacts),
    offReason: state.canReviewDeletion ? null : state.deletionText,
    actions: [
      RowAction(
        label: 'Review deletion',
        enabled: state.canReviewDeletion,
        onTap: commands.pressReviewDeletion,
      ),
    ],
    exit: .clear,
    onExit: commands.clearSelection,
  );
}
