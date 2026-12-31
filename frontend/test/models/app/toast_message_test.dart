import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/toast_message.dart';

void main() {
  _detailTests();
  void undo() {}
  void retry() {}

  ToastMessage toast({
    String message = 'Set aside',
    ToastActionKind kind = .undo,
    void Function()? onPressed,
  }) => ToastMessage(
    message,
    action: ToastAction(kind, onPressed: onPressed ?? undo),
  );

  test('a toast is plain value-equal data', () {
    expect(identical(toast(), toast()), isFalse);
    expect(toast(), toast());
    expect(toast().hashCode, toast().hashCode);
    expect(toast().action, toast().action);

    expect(toast() == toast(message: 'Removed'), isFalse);
    expect(toast() == toast(kind: .tryAgain), isFalse);
    expect(toast() == toast(onPressed: retry), isFalse);
    expect(toast() == ToastMessage('Set aside'), isFalse);
    expect(ToastMessage('Set aside'), ToastMessage('Set aside'));
    expect(ToastMessage('Set aside').action, isNull);
  });
}

void _detailTests() {
  test('a toast can have a second line, which counts when two are '
      'compared', () {
    const message = 'Plays next.';
    const toast = ToastMessage(message, detail: 'After this one.');
    expect(toast.detail, 'After this one.');
    expect(toast == ToastMessage(message, detail: 'After this one.'), true);
    expect(toast == const ToastMessage(message, detail: 'At the end.'), false);
    expect(toast == const ToastMessage(message), false);
    expect(const ToastMessage(message).detail, isNull);
  });
}
