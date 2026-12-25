import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/manage_library/deletions_viewmodel.dart';
import 'package:frontend/features/manage_library/view/deletions_lists.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';

/// The page of the deletions: 'Deleting' and 'Receipts', each while it has a
/// row, and Load more while the server has older receipts.
///
/// Under the title stand how many run and how many receipts are shown, each
/// while there is one: '1 running · 5 receipts'.
class DeletionsPage extends ConsumerWidget {
  const DeletionsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(deletionsStateProvider);
    final commands = ref.watch(deletionsCommandsProvider);
    return OsmlLayoutBuilder(
      builder: (_, layout) => PageTemplate(
        PageSpec(
          title: PageTitle('Deletion history', lineBelow: _numbersOf(state)),
          exit: .back,
          body: [
            PageState(
              status: state.status,
              loading: const LoadingLook(shape: .rows),
              // No state of the page has an action.
              onAction: (_) {},
              onTryAgain: commands.pressTryAgain,
              slivers: [
                DeletionsLists(state, commands, layout: layout),
                ListEnd(
                  status: state.moreStatus,
                  onTryAgain: commands.pressTryAgain,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Null where there is nothing to count.
  static String? _numbersOf(DeletionsState state) {
    final running = state.unfinished.where((row) => !row.needsAttention).length;
    final receipts = state.receipts.length;
    final numbers = [
      if (running > 0) '${formatCount(running)} running',
      if (receipts > 0) countText(receipts, '1 receipt', 'receipts'),
    ];
    return numbers.isEmpty ? null : numbers.join(RowWords.betweenFacts);
  }
}
