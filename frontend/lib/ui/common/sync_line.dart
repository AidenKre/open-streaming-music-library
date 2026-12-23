import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/sync_line.dart';

/// What [line] says about the library sync, for the place above a list. It is a
/// box as wide as its room; a long message goes on in more lines.
///
/// A [SyncFailedLine] has the button 'Try again', and a [ServerRestoredLine]
/// has 'Settings', where this device can be reset. No other line has a button,
/// and a [NoSyncLine] takes no room.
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
  Widget build(BuildContext context) => throw UnimplementedError();
}
