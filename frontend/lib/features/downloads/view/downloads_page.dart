import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/features/downloads/view/downloads_lists.dart';
import 'package:frontend/features/downloads/view/downloads_measures.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';

/// The page of the downloads: 'Active', 'Queued' and 'Finished' with Clear,
/// each while it has a row. On a wide layout Finished stands right of the other
/// two, else below them.
///
/// Under the title stand how many tracks run and wait, also when that is none,
/// and the quality set for new downloads: '3 active · 8 queued · 192 kbps'.
/// While offline, [downloadsOfflineMessage] stands between that and the lists.
///
/// A row leaves out what is not known. Where the original does not play here,
/// it says so beside the quality.
class DownloadsPage extends ConsumerWidget {
  const DownloadsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(downloadsStateProvider);
    final commands = ref.watch(downloadsCommandsProvider);
    return OsmlLayoutBuilder(
      builder: (_, layout) {
        final measures = DownloadsMeasures.of(layout);
        final isWide = measures == .wide;
        final numbers = _numbersOf(state);
        return PageTemplate(
          PageSpec(
            title: PageTitle('Downloads', lineBelow: isWide ? null : numbers),
            exit: .back,
            body: [
              SliverPadding(
                padding: EdgeInsets.only(
                  left: measures.left,
                  right: measures.right,
                ),
                sliver: SliverToBoxAdapter(
                  child: isWide
                      ? _WideHead(
                          numbers,
                          onDownload: commands.pressDownloadMusic,
                        )
                      : _downloadMusic(commands.pressDownloadMusic),
                ),
              ),
              if (state.isOffline)
                SliverPadding(
                  padding: EdgeInsets.only(
                    left: measures.left + measures.besideNotice,
                    right: measures.right + measures.besideNotice,
                  ),
                  sliver: const SliverToBoxAdapter(
                    child: StatusLine.running(downloadsOfflineMessage),
                  ),
                ),
              PageState(
                status: state.status,
                // The state has no action and never fails.
                onAction: (_) {},
                onTryAgain: () {},
                slivers: [DownloadsLists(state, commands, measures: measures)],
              ),
            ],
          ),
        );
      },
    );
  }

  static String _numbersOf(DownloadsState state) => [
    '${formatCount(state.activeCount)} active',
    '${formatCount(state.queuedCount)} queued',
    state.quality,
  ].join(RowWords.betweenFacts);
}

Button _downloadMusic(VoidCallback onTap) =>
    Button(label: 'Download music', onTap: onTap);

/// The numbers and 'Download music' on one line.
class _WideHead extends StatelessWidget {
  const _WideHead(this.numbers, {required this.onDownload});

  final String numbers;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) => Row(
    spacing: context.osml.space(.md),
    children: [
      Expanded(
        child: Text(
          numbers,
          style: context.osml
              .type(.body)
              .copyWith(color: context.osml.color(.textMuted)),
        ),
      ),
      ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 190, maxHeight: 44),
        child: _downloadMusic(onDownload),
      ),
    ],
  );
}
