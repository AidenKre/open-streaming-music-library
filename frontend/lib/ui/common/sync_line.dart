import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/ui/design/refresh_button.dart';

import 'status_line.dart';

/// What [line] says about the sync with the server, for the place above a list.
/// It is a box as wide as its room; a long message goes on in more lines.
///
/// A [SyncFailedLine] has the button 'Try again'. A [ServerRestoredLine] and a
/// [ListensRestoredLine] have 'Settings', where this device can be reset. No
/// other line has a button, and a [NoSyncLine] takes no room.
///
/// Most syncs start by themselves, so a [SyncingLine] moves nothing below this:
/// until that sync has ended, what the one before it said stays.
class SyncLineView extends StatefulWidget {
  const SyncLineView({
    super.key,
    required this.line,
    required this.onTryAgain,
    required this.onOpenSettings,
    this.padding = EdgeInsets.zero,
  });

  final SyncLine line;

  /// Syncs again. The refresh buttons of the page are busy until it completes.
  final Future<void> Function() onTryAgain;

  final VoidCallback onOpenSettings;

  /// Around the words, while there are any.
  final EdgeInsets padding;

  @override
  State<SyncLineView> createState() => _SyncLineViewState();
}

class _SyncLineViewState extends State<SyncLineView> {
  /// How the last sync ended.
  SyncLine _end = const NoSyncLine();

  @override
  void initState() {
    super.initState();
    _takeEnd();
  }

  @override
  void didUpdateWidget(SyncLineView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _takeEnd();
  }

  void _takeEnd() {
    if (widget.line is! SyncingLine) _end = widget.line;
  }

  @override
  Widget build(BuildContext context) => switch (_end) {
    NoSyncLine() || SyncingLine() => const SizedBox.shrink(),
    SyncFailedLine() => _failed(
      SyncFailedLine.sentence,
      action: (
        label: 'Try again',
        onTap: () => RefreshScope.run(context, widget.onTryAgain),
      ),
    ),
    SyncRefusedLine(:final message) => _failed(message),
    ServerRestoredLine() => _failed(
      ServerRestoredLine.sentence,
      action: (label: 'Settings', onTap: widget.onOpenSettings),
    ),
    ListensRestoredLine() => _failed(
      ListensRestoredLine.sentence,
      action: (label: 'Settings', onTap: widget.onOpenSettings),
    ),
  };

  Widget _failed(
    String message, {
    ({String label, VoidCallback onTap})? action,
  }) => Padding(
    padding: widget.padding,
    child: StatusLine.failed(message, action: action),
  );
}
