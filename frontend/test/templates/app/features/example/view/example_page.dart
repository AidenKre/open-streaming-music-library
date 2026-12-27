import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/shimmer.dart';

import '../example_viewmodel.dart';

/// The page of [album]: its title, its artist, which is a button, and how many
/// tracks it has. While there is nothing of it to show, the page says why, with
/// a button 'Try again' where that can help.
class ExamplePage extends ConsumerWidget {
  const ExamplePage({super.key, required this.album});

  /// The key of the button 'Try again'.
  static const retryKey = ValueKey('example.retry');

  final AlbumScope album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ExampleState(:status, :title, :artist, :trackCount) = ref.watch(
      exampleStateProvider(album),
    );
    final commands = ref.watch(exampleCommandsProvider(album));
    return PageTemplate(
      PageSpec(
        exit: .back,
        title: title == null
            ? null
            : PageTitle(
                title,
                kind: .item,
                lineBelow: trackCount == null
                    ? null
                    : countText(trackCount, '1 track', 'tracks'),
              ),
        actions: [
          if (artist != null)
            Button(label: artist, kind: .textOnly, onTap: commands.pressArtist),
        ],
        body: [
          SliverPadding(
            padding: EdgeInsets.all(context.osml.space(.lg)),
            sliver: SliverToBoxAdapter(
              child: switch (status) {
                LoadingStatus() => const RowShimmer(),
                EmptyStatus(:final message) => _Reason(message),
                ErrorStatus(:final message, :final canRetry) => _Reason(
                  message,
                  onRetry: canRetry ? commands.retry : null,
                ),
                ReadyStatus() => const SizedBox.shrink(),
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Why there is no album to show.
class _Reason extends StatelessWidget {
  const _Reason(this.message, {this.onRetry});

  final String? message;

  /// Null where trying again cannot help.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return Column(
      crossAxisAlignment: .start,
      spacing: osml.space(.md),
      children: [
        if (message case final message?)
          Text(
            message,
            style: osml.type(.body).copyWith(color: osml.color(.text)),
          ),
        if (onRetry case final onRetry?)
          Button(key: ExamplePage.retryKey, label: 'Try again', onTap: onRetry),
      ],
    );
  }
}
