import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/duplicates/duplicates_viewmodel.dart';
import 'package:frontend/features/duplicates/view/duplicate_pair_view.dart';
import 'package:frontend/features/duplicates/view/duplicates_head.dart';
import 'package:frontend/features/duplicates/view/duplicates_measures.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/refresh_button.dart';

/// Possible duplicates: what the scan found, the Open and the Dismissed list,
/// and one pair at a time, whose copies can be listened to, edited and deleted.
///
/// A new pair, and a list that is chosen, begin at the top of the page.
class DuplicatesPage extends ConsumerWidget {
  const DuplicatesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(duplicatesStateProvider);
    final commands = ref.watch(duplicatesCommandsProvider);
    return OsmlLayoutBuilder(
      builder: (_, layout) {
        final measures = DuplicatesMeasures.of(layout);
        return PageTemplate(
          PageSpec(
            title: PageTitle(
              'Possible duplicates',
              lineBelow: measures == .wide
                  ? null
                  : 'A preview pauses your music',
            ),
            exit: .back,
            refresh: RefreshButton(
              enabled: state.canRefresh,
              onRefresh: () async => commands.pressRefresh(),
            ),
            listValue: (state.filter, state.pair?.id),
            body: [
              SliverToBoxAdapter(
                child: DuplicatesHead(state, commands, measures: measures),
              ),
              PageState(
                status: state.status,
                loading: const LoadingLook(shape: .rows),
                // The state has no action.
                onAction: (_) {},
                onTryAgain: commands.retry,
                slivers: [
                  if (state.pair case final pair?)
                    SliverToBoxAdapter(
                      // Nothing under a finger is taken over to another pair.
                      child: KeyedSubtree(
                        key: ValueKey(pair.id),
                        child: DuplicatePairView(
                          state,
                          commands,
                          pair: pair,
                          measures: measures,
                        ),
                      ),
                    ),
                  ListEnd(status: state.moreStatus, onTryAgain: commands.retry),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
