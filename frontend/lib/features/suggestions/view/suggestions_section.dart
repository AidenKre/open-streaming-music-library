import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/suggestions/suggestions_viewmodel.dart';
import 'package:frontend/features/suggestions/view/suggestion_rail_view.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/shimmer.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The suggestion rails, for Home: below each other, each a line of tracks that
/// scrolls sideways. Without a rail it takes no room.
///
/// It brings the margins of a page, so it is given the whole width of one: the
/// lines scroll out at its edges.
class SuggestionsSection extends ConsumerWidget {
  const SuggestionsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(suggestionsStateProvider);
    final commands = ref.watch(suggestionsCommandsProvider);
    return OsmlTextScaleCap(
      child: OsmlLayoutBuilder(
        builder: (context, layout) => ShimmerGroup(
          child: Column(
            crossAxisAlignment: .stretch,
            spacing: context.osml.space(.lg),
            children: [
              for (final rail in state.rails)
                SuggestionRailView(
                  key: ValueKey(rail.rail),
                  rail,
                  state,
                  commands,
                  layout: layout,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
