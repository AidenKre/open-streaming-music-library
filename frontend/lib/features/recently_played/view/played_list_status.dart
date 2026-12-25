import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/design/osml_theme.dart';

/// What stands below the heading of a list that has no rows: that they load,
/// that there are none, or that they could not be read, with 'Try again'.
class PlayedListStatus extends StatelessWidget {
  const PlayedListStatus(this.status, {super.key, required this.onTryAgain});

  final LoadStatus status;
  final VoidCallback onTryAgain;

  /// Where the words of a heading begin.
  static const _left = 2.0;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(left: _left, bottom: context.osml.space(.sm)),
    child: switch (status) {
      LoadingStatus() => const StatusLine.running('Loading…'),
      EmptyStatus(:final message) => StatusLine.running(message ?? ''),
      ErrorStatus(:final message, :final canRetry) => StatusLine.failed(
        message,
        action: canRetry ? (label: 'Try again', onTap: onTryAgain) : null,
      ),
      ReadyStatus() => const SizedBox.shrink(),
    },
  );
}
