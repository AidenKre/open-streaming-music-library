import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/features/settings/view/fact_lines.dart';
import 'package:frontend/features/settings/view/storage_section.dart';
import 'package:frontend/features/settings/view/sync_parts_section.dart';
import 'package:frontend/features/settings/view/sync_storage_measures.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/section.dart';

/// The page Sync & storage: how the history sync, the sign-in, the uploads and
/// the clean-up stand, when the last syncs were, and the room that the
/// downloads take. On a wide layout the storage stands in a column of its own
/// at the right.
class SyncStoragePage extends ConsumerWidget {
  const SyncStoragePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(syncStorageStateProvider);
    final commands = ref.watch(syncStorageCommandsProvider);
    return OsmlLayoutBuilder(
      builder: (_, layout) {
        final measures = SyncStorageMeasures.of(layout);
        final parts = SyncPartsSection(
          state.parts,
          commands,
          measures: measures,
        );
        final storage = StorageSection(state, measures: measures);
        final syncs = state.recentSyncs.isEmpty && state.libraryProblem == null
            ? null
            : _RecentSyncs(state, measures: measures);
        final albums = switch (state.largestAlbums) {
          null => null,
          final albums => LargestAlbumsSection(
            albums,
            measures: measures,
            onOpenDownloaded: commands.openDownloaded,
          ),
        };
        return PageTemplate(
          PageSpec(
            title: const PageTitle('Sync & storage'),
            exit: .back,
            body: [
              SliverPadding(
                padding: EdgeInsets.only(
                  left: measures.left,
                  top: measures.top,
                  right: measures.right,
                ),
                sliver: SliverToBoxAdapter(
                  child: measures == .wide
                      ? _columns([parts, ?syncs], [storage, ?albums])
                      : _column([parts, storage, ?syncs, ?albums], measures),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  static Widget _column(List<Widget> sections, SyncStorageMeasures measures) =>
      Column(
        crossAxisAlignment: .stretch,
        spacing: measures.betweenSections,
        children: sections,
      );

  static const _betweenColumns = 80.0;

  /// The first heading at the right stands as high as the first row, so its
  /// empty room above begins higher.
  static const _aboveRows = 15.0;

  static Widget _columns(List<Widget> left, List<Widget> right) => Row(
    crossAxisAlignment: .start,
    spacing: _betweenColumns,
    children: [
      Expanded(
        flex: 652,
        child: Padding(
          padding: const EdgeInsets.only(top: _aboveRows),
          child: _column(left, .wide),
        ),
      ),
      Expanded(flex: 436, child: _column(right, .wide)),
    ],
  );
}

class _RecentSyncs extends StatelessWidget {
  const _RecentSyncs(this.state, {required this.measures});

  final SyncStorageState state;
  final SyncStorageMeasures measures;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      const Section('Recent sync'),
      Padding(
        padding: EdgeInsets.only(
          left: SyncStorageMeasures.beforeText,
          top: measures.aboveSyncs,
          right: measures.afterLine,
        ),
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            if (state.libraryProblem case final problem?)
              StatusLine.failed(problem),
            FactLines(state.recentSyncs, betweenLines: measures.betweenLines),
          ],
        ),
      ),
    ],
  );
}
