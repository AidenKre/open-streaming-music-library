import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/features/get_info/view/get_info_collection_tags.dart';
import 'package:frontend/features/get_info/view/get_info_layout.dart';
import 'package:frontend/features/get_info/view/get_info_words.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/common/row_words.dart';

/// What is known of an album or an artist: the tags that all of its tracks can
/// be given, and the facts of them.
///
/// The page must be in a tab: a yes to 'Discard your changes?' closes it there.
class GetInfoCollectionPage extends ConsumerWidget {
  const GetInfoCollectionPage({super.key, required this.collection});

  final CollectionScope collection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(getInfoCollectionStateProvider(collection));
    final commands = ref.watch(getInfoCollectionCommandsProvider(collection));
    final facts = state.facts;
    return GetInfoLayout(
      state: state,
      commands: commands,
      lineBelowTitle: joinKnownFacts([
        state.title,
        state.artist,
      ], separator: RowWords.betweenFacts),
      tags: CollectionTags(collection, state, commands),
      facts: facts == null ? const [] : collectionFactLines(facts),
      convertSentence: convertSentence(facts?.trackCount ?? 0),
      editedCount: state.editedCount,
      fileCount: state.fileCount,
    );
  }
}
