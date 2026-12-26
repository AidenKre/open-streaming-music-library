import 'package:frontend/features/get_info/get_info_viewmodel.dart';

/// Records what the sheet of the edits that need the person reports.
class FakeEditIssuesCommands implements EditIssuesCommands {
  final calls = <String>[];

  @override
  void pressKeepMine(int id) => calls.add('keep $id');

  @override
  void pressTakeServer(int id) => calls.add('take $id');

  @override
  void pressReview(int id) => calls.add('review $id');

  @override
  void pressReadMergeAgain() => calls.add('read merge');

  @override
  void pressMerge() => calls.add('merge');

  @override
  void pressDiscardRename() => calls.add('discard');

  @override
  void pressDecideLater() => calls.add('later');

  @override
  void pressDismiss(int id) => calls.add('dismiss $id');

  @override
  void pressTryAgain(int id) => calls.add('try $id');

  @override
  void retry() => calls.add('read again');

  @override
  void close() => calls.add('close');
}
