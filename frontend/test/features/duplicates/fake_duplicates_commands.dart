import 'package:frontend/features/duplicates/duplicates_viewmodel.dart';
import 'package:frontend/models/duplicate_pair_status.dart';

/// Records what the page asks of both its view models, in one list.
class FakeDuplicatesCommands
    implements DuplicatesCommands, CopyActionsCommands {
  final calls = <String>[];

  @override
  void setFilter(DuplicatePairStatus filter) =>
      calls.add('filter ${filter.name}');

  @override
  void pressPrevious() => calls.add('previous');

  @override
  void pressNext() => calls.add('next');

  @override
  void pressSetAside(String id) => calls.add('set aside $id');

  @override
  void pressRestore(String id) => calls.add('restore $id');

  @override
  Future<void> pressRefresh() async => calls.add('refresh');

  @override
  void retry() => calls.add('retry');

  @override
  void pressSettings() => calls.add('settings');

  @override
  void pressPreview(String id) => calls.add('preview $id');

  @override
  void seekPreview(String id, Duration position) =>
      calls.add('seek $id ${position.inSeconds}');

  @override
  void pressEditTags(String id) => calls.add('tags $id');

  @override
  void pressDelete(String id) => calls.add('delete $id');
}
