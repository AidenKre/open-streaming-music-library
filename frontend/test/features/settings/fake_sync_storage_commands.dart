import 'package:frontend/features/settings/settings_viewmodel.dart';

/// Records what the views of the page Sync & storage report.
class FakeSyncStorageCommands implements SyncStorageCommands {
  final calls = <String>[];

  @override
  void toggleDetails(SyncPart part) => calls.add('toggle ${part.name}');

  @override
  void retryHistory() => calls.add('retry');

  @override
  void keepServerVersion(String eventUuid) => calls.add('keep $eventUuid');

  @override
  void openDownloaded() => calls.add('open downloaded');
}
