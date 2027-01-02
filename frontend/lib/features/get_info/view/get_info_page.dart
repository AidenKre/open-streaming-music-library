import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/features/get_info/view/get_info_layout.dart';
import 'package:frontend/features/get_info/view/get_info_track_tags.dart';
import 'package:frontend/features/get_info/view/get_info_words.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/common/row_words.dart';

/// What is known of [track]: its tags, which can be edited here, and the facts
/// of its files. The page must be in a tab: a yes to 'Discard your changes?'
/// closes it there.
class GetInfoPage extends ConsumerWidget {
  const GetInfoPage({super.key, required this.track});

  final TrackScope track;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(getInfoStateProvider(track));
    final commands = ref.watch(getInfoCommandsProvider(track));
    return GetInfoLayout(
      state: state,
      commands: commands,
      lineBelowTitle: state.isSingle
          ? '${state.title}${RowWords.betweenFacts}single'
          : state.title,
      tags: TrackTags(track, state, commands),
      facts: trackFactLines(state.facts, isSingle: state.isSingle),
      convertSentence: convertSentence(1),
      editedCount: 1,
      fileCount: 1,
    );
  }
}
