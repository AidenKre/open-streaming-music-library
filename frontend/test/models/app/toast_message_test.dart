import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/toast_message.dart';

void main() {
  void undo() {}
  void retry() {}

  ToastMessage toast({
    String message = 'Set aside',
    String label = 'Undo',
    void Function()? onPressed,
  }) => ToastMessage(
    message,
    action: ToastAction(label: label, onPressed: onPressed ?? undo),
  );

  test('a toast is plain value-equal data', () {
    expect(identical(toast(), toast()), isFalse);
    expect(toast(), toast());
    expect(toast().hashCode, toast().hashCode);
    expect(toast().action, toast().action);

    expect(toast() == toast(message: 'Removed'), isFalse);
    expect(toast() == toast(label: 'Retry'), isFalse);
    expect(toast() == toast(onPressed: retry), isFalse);
    expect(toast() == ToastMessage('Set aside'), isFalse);
    expect(ToastMessage('Set aside'), ToastMessage('Set aside'));
    expect(ToastMessage('Set aside').action, isNull);
  });
}
