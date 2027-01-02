import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';

import '../example_viewmodel.dart';

/// The page of [album]: its title, its artist, which is a button, and how many
/// tracks it has. While there is nothing of it to show, a [PageState] stands in
/// its place.
class ExamplePage extends ConsumerWidget {
  const ExamplePage({super.key, required this.album});

  /// The key of the [PageState]. Where that offers 'Try again', it is the first
  /// button in it.
  static const stateKey = ValueKey('example.state');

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
                lineBelow: trackCount == null
                    ? null
                    : countText(trackCount, '1 track', 'tracks'),
              ),
        actions: [
          if (artist != null)
            Button(label: artist, kind: .textOnly, onTap: commands.pressArtist),
        ],
        body: [
          PageState(
            key: stateKey,
            status: status,
            loading: const LoadingLook(shape: .rows),
            // No state of an album has an action.
            onAction: (_) {},
            onTryAgain: commands.retry,
            slivers: const [],
          ),
        ],
      ),
    );
  }
}
