import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/button.dart';

/// A state around sign-in on its card: what it says, what a reset deletes where
/// it offers one, and what can be done about it.
class AuthStatePage extends StatelessWidget {
  const AuthStatePage({
    super.key,
    required this.title,
    required this.message,
    this.deletionLead,
    this.footnote,
    this.buttons = const [],
  });

  final String title;
  final String message;

  /// Above what a reset deletes; null where none is offered.
  final String? deletionLead;
  final String? footnote;

  /// The main one last.
  final List<Button> buttons;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
