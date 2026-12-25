import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/sync_line.dart';

import 'status_line.dart';

/// What [line] says about the sync with the server, for the place above a list.
/// It is a box as wide as its room; a long message goes on in more lines.
///
/// A [SyncFailedLine] has the button 'Try again'. A [ServerRestoredLine] and a
/// [ListensRestoredLine] have 'Settings', where this device can be reset. No
/// other line has a button, and a [NoSyncLine] takes no room.
class SyncLineView extends StatelessWidget {
  const SyncLineView({
    super.key,
    required this.line,
    required this.onTryAgain,
    required this.onOpenSettings,
  });

  final SyncLine line;
  final VoidCallback onTryAgain;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) => switch (line) {
    NoSyncLine() => const SizedBox.shrink(),
    SyncingLine() => const StatusLine.running(SyncingLine.sentence),
    SyncFailedLine() => StatusLine.failed(
      SyncFailedLine.sentence,
      action: (label: 'Try again', onTap: onTryAgain),
    ),
    SyncRefusedLine(:final message) => StatusLine.failed(message!),
    ServerRestoredLine() => StatusLine.failed(
      ServerRestoredLine.sentence,
      action: (label: 'Settings', onTap: onOpenSettings),
    ),
    ListensRestoredLine() => StatusLine.failed(
      ListensRestoredLine.sentence,
      action: (label: 'Settings', onTap: onOpenSettings),
    ),
  };
}
