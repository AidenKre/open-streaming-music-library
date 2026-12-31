import 'package:frontend/models/app/value_equal.dart';

/// What the button on a toast does.
enum ToastActionKind {
  undo('Undo'),
  tryAgain('Try again'),
  openDeletionHistory('Deletion history');

  const ToastActionKind(this.label);

  final String label;
}

/// The button on a toast. It calls the model, never a view model: the view
/// model that raised the toast may be gone.
final class ToastAction extends ValueEqual {
  const ToastAction(this.kind, {required this.onPressed});

  final ToastActionKind kind;
  final void Function() onPressed;

  String get label => kind.label;

  @override
  List<Object?> get fields => [kind, onPressed];
}

final class ToastMessage extends ValueEqual {
  const ToastMessage(this.message, {this.detail, this.action});

  final String message;

  /// A second line under [message]; null when there is none.
  final String? detail;
  final ToastAction? action;

  @override
  List<Object?> get fields => [message, detail, action];
}
