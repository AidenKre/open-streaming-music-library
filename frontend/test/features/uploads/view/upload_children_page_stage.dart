import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/uploads/uploads.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/upload_item_state.dart';

import '../../../helpers/activity_fakes.dart' show TestValue, testValue;
import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';

const childrenOpened = OpenUploadChildren(batchUuid: 'batch', itemUuid: 'zip');

class FakeChildrenCommands implements UploadChildrenCommands {
  final calls = <String>[];

  @override
  void loadMore() => calls.add('load more');

  @override
  void pressTryAgain() => calls.add('try again');

  @override
  void pressReview(String itemUuid) => calls.add('review $itemUuid');

  @override
  void onShownAgain() => calls.add('shown again');
}

UploadChildEntry childEntry(
  String name, {
  UploadItemState state = .reviewReady,
  String statusText = 'Ready for review',
  String? detailText,
  bool needsAttention = false,
  bool offersReview = false,
}) => UploadChildEntry(
  id: name,
  name: name,
  state: state,
  statusText: statusText,
  detailText: detailText,
  needsAttention: needsAttention,
  offersReview: offersReview,
);

UploadChildrenState childrenState({
  String? archiveName = 'New Music',
  LoadStatus status = const ReadyStatus(),
  List<UploadChildEntry> files = const [],
  LoadStatus? nextPage,
  String? countsText,
  bool canUseServer = true,
  String? offReason,
}) => UploadChildrenState(
  archiveName: archiveName,
  status: status,
  files: files,
  nextPage: nextPage,
  countsText: countsText,
  canUseServer: canUseServer,
  offReason: offReason,
);

/// What the view model of the page says, set by the test.
class ChildrenStage {
  ChildrenStage(UploadChildrenState state) : state = testValue(state);

  final NotifierProvider<TestValue<UploadChildrenState>, UploadChildrenState>
  state;
  final commands = FakeChildrenCommands();

  late final List<Override> overrides = [
    uploadChildrenStateProvider(
      childrenOpened,
    ).overrideWithBuild((ref, _) => ref.watch(state)),
    uploadChildrenCommandsProvider(childrenOpened).overrideWithValue(commands),
  ];

  /// [around] puts the page below what it is to find there.
  Future<void> show(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    Widget Function(Widget page) around = _asItIs,
  }) => pumpApp(
    tester,
    around(const UploadChildrenPage(childrenOpened)),
    surface: size,
    overrides: overrides,
    wrap: (page, overrides) => ProviderScope(
      key: UniqueKey(),
      overrides: overrides,
      child: osmlApp(.dark, page),
    ),
  );

  static Widget _asItIs(Widget page) => page;

  Future<void> change(WidgetTester tester, UploadChildrenState value) async {
    ProviderScope.containerOf(
      tester.element(find.byType(UploadChildrenPage)),
    ).read(state.notifier).set(value);
    await tester.pump();
  }
}
