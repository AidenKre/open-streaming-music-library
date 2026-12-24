import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/top_bar/top_bar_viewmodel.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

/// Says in one line whether the server is reached: 'online', with the number of
/// tracks after it where that is known, '219 tracks', or 'offline'. Each has
/// its sign before it.
class ConnectionText extends ConsumerWidget {
  const ConnectionText({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (isOffline, trackCount) = ref.watch(
      topBarStateProvider.select((bar) => (bar.isOffline, bar.trackCount)),
    );
    final connection = isOffline ? 'offline' : 'online';
    final OsmlColor ink = isOffline ? .error : .success;
    final count = trackCount == null
        ? null
        : countText(trackCount, '1 track', 'tracks');
    return OsmlTextScaleCap(
      child: Semantics(
        label: [connection, ?count].join(', '),
        excludeSemantics: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Sign(isOffline ? .close : .done, label: connection, ink: ink),
            const SizedBox(width: 5),
            _Words(
              connection,
              ink: ink,
              weight: isOffline ? const FontWeight(520) : null,
            ),
            if (count != null) ...[
              SizedBox(width: context.osml.space(.md)),
              _Words(count, ink: .textMuted),
            ],
          ],
        ),
      ),
    );
  }
}

class _Words extends StatelessWidget {
  const _Words(this.words, {required this.ink, this.weight});

  final String words;
  final OsmlColor ink;

  /// Null for that of the body text.
  final FontWeight? weight;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return Text(
      words,
      maxLines: 1,
      style: osml
          .type(.body)
          .copyWith(color: osml.color(ink), fontWeight: weight),
    );
  }
}
