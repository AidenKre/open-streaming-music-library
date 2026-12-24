import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';

void main() {
  // Built at run time, so equality is never identity.
  List<PageAction> actions([PageAction first = PageAction.uploadFiles]) => [
    first,
    PageAction.browseServer,
  ];

  ErrorStatus error({
    String message = 'No answer',
    String? reason,
    bool canRetry = true,
    PageAction first = PageAction.uploadFiles,
  }) => ErrorStatus(
    message: message,
    reason: reason,
    canRetry: canRetry,
    actions: actions(first),
  );

  void expectSame(LoadStatus Function() make) {
    expect(identical(make(), make()), isFalse);
    expect(make(), make());
    expect(make().hashCode, make().hashCode);
  }

  test('a status is value-equal data', () {
    expectSame(() => LoadingStatus(done: 1, total: 5));
    expectSame(() => EmptyStatus(message: 'Empty', actions: actions()));
    expectSame(error);
    expectSame(ReadyStatus.new);

    expect(LoadingStatus(done: 1) == LoadingStatus(done: 2), isFalse);
    expect(LoadingStatus(total: 1) == LoadingStatus(total: 2), isFalse);
    expect(
      EmptyStatus(actions: actions()) ==
          EmptyStatus(actions: actions(PageAction.retrySync)),
      isFalse,
    );
    expect(EmptyStatus(message: 'a') == EmptyStatus(message: 'b'), isFalse);
    expect(error() == error(message: 'Refused'), isFalse);
    expect(error() == error(reason: 'Timeout'), isFalse);
    expect(error() == error(canRetry: false), isFalse);
    expect(error() == error(first: PageAction.playOffline), isFalse);
    expect(LoadingStatus() == ReadyStatus(), isFalse);
    expect(EmptyStatus() == ReadyStatus(), isFalse);
  });

  test('an unknown count is null, not zero', () {
    expect(LoadingStatus().done, isNull);
    expect(LoadingStatus().total, isNull);
    expect(LoadingStatus() == LoadingStatus(done: 0, total: 0), isFalse);
  });
}
