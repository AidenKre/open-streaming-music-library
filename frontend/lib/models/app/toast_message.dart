import 'package:frontend/models/app/value_equal.dart';

/// The button on a toast. It calls the model, never a view model: the view
/// model that raised the toast may be gone.
final class ToastAction extends ValueEqual {
  const ToastAction({required this.label, required this.onPressed});

  final String label;
  final void Function() onPressed;

  @override
  List<Object?> get fields => [label, onPressed];
}

final class ToastMessage extends ValueEqual {
  const ToastMessage(this.message, {this.action});

  final String message;
  final ToastAction? action;

  @override
  List<Object?> get fields => [message, action];
}
