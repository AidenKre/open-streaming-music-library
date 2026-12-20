import 'package:flutter/foundation.dart';

// Value-equal: two toasts are equal when the words and the callback are.

/// The button on a toast. It calls the model, never a view model: the view
/// model that raised the toast may be gone.
@immutable
final class ToastAction {
  const ToastAction({required this.label, required this.onPressed});

  final String label;
  final void Function() onPressed;
}

@immutable
final class ToastMessage {
  const ToastMessage(this.message, {this.action});

  final String message;
  final ToastAction? action;
}
