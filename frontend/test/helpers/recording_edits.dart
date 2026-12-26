import 'package:frontend/ui/edit_controller.dart';

/// [EditControls] that note what is asked of them in [calls].
class RecordingEdits implements EditControls {
  RecordingEdits(this.calls);
  final List<String> calls;
  @override
  Future<void> resolveKeepMine(int entryId) async => calls.add('keep $entryId');
  @override
  Future<void> resolveTakeServer(int entryId) async =>
      calls.add('take $entryId');
  @override
  Future<void> dismissRejected(int entryId) async =>
      calls.add('dismiss $entryId');
  @override
  Future<void> giveUpWaiting(int entryId) async =>
      calls.add('give up $entryId');
}
