import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/features/downloads/view/changed_downloads_row.dart';
import 'package:frontend/features/downloads/view/damaged_downloads_section.dart';
import 'package:frontend/features/downloads/view/downloads_lists.dart';
import 'package:frontend/features/downloads/view/downloads_measures.dart';
import 'package:frontend/features/downloads/view/downloads_usage_section.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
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
/// and the quality set for new downloads: '3 active · 8 queued · 192 kbps', and
/// the room that the downloads take, while there is one. Between that and the
/// lists stand [downloadsOfflineMessage] while offline, or
/// [unavailableUntilServerAnswersMessage] while the server could not be
/// checked, how many downloads changed on the server, and the damaged ones.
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
              _inMargins(
                measures,
                isWide
                    ? _WideHead(
                        numbers,
                        usage: _usageOf(state, isWide: true),
                        onDownload: commands.pressDownloadMusic,
                      )
                    : _CompactHead(
                        usage: _usageOf(state, isWide: false),
                        onDownload: commands.pressDownloadMusic,
                      ),
              ),
              if (state.isOffline || state.isWaitingForServer)
                _inMargins(
                  measures,
                  isNotice: true,
                  StatusLine.running(
                    state.isOffline
                        ? downloadsOfflineMessage
                        : unavailableUntilServerAnswersMessage,
                  ),
                ),
              if (state.changed.isNotEmpty)
                _inMargins(
                  measures,
                  isNotice: true,
                  ChangedDownloadsRow(count: state.changed.length),
                ),
              if (state.damaged.isNotEmpty)
                DamagedDownloadsSection(state, commands, measures: measures),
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

  static Widget _inMargins(
    DownloadsMeasures measures,
    Widget child, {
    bool isNotice = false,
  }) {
    final more = isNotice ? measures.besideNotice : 0;
    return SliverPadding(
      padding: EdgeInsets.only(
        left: measures.left + more,
        right: measures.right + more,
      ),
      sliver: SliverToBoxAdapter(child: child),
    );
  }

  /// Null without a download.
  static Widget? _usageOf(DownloadsState state, {required bool isWide}) =>
      switch (state.usage) {
        final usage? when usage.trackCount > 0 => DownloadsUsageSection(
          usage,
          volumeBytes: state.volumeBytes,
          isWide: isWide,
        ),
        _ => null,
      };

  static String _numbersOf(DownloadsState state) => [
    '${formatCount(state.activeCount)} active',
    '${formatCount(state.queuedCount)} queued',
    state.quality,
  ].join(RowWords.betweenFacts);
}

Button _downloadMusic(VoidCallback onTap) =>
    Button(label: 'Download music', onTap: onTap);

/// 'Download music' and the line about the [usage] under it.
class _CompactHead extends StatelessWidget {
  const _CompactHead({required this.usage, required this.onDownload});

  final Widget? usage;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      _downloadMusic(onDownload),
      if (usage case final usage?)
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: context.osml.space(.xs),
            vertical: context.osml.space(.sm),
          ),
          child: usage,
        ),
    ],
  );
}

/// The numbers, the [usage] and 'Download music' beside each other.
class _WideHead extends StatelessWidget {
  const _WideHead(
    this.numbers, {
    required this.usage,
    required this.onDownload,
  });

  final String numbers;
  final Widget? usage;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: .start,
    spacing: context.osml.space(.md),
    children: [
      Expanded(
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          alignment: .centerLeft,
          child: Text(
            numbers,
            style: context.osml
                .type(.body)
                .copyWith(color: context.osml.color(.textMuted)),
          ),
        ),
      ),
      if (usage case final usage?)
        Padding(
          padding: EdgeInsets.only(right: context.osml.space(.lg)),
          child: SizedBox(width: 336, child: usage),
        ),
      ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 190, maxHeight: 44),
        child: _downloadMusic(onDownload),
      ),
    ],
  );
}
