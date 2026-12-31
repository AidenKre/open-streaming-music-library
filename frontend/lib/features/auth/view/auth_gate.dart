import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/features/auth/view/auth_pages.dart';

/// The signed-in app while a session is open, and else the pages before it.
class AuthGate extends ConsumerWidget {
  const AuthGate({super.key, required this.child});

  /// The signed-in app.
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isOpen = ref.watch(
      authStateProvider.select((state) => state.isAppOpen),
    );
    return isOpen ? child : const AuthPages();
  }
}
