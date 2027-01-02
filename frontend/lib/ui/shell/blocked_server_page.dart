import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/auth/auth.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';

/// The answers to a blocked server, as a page above the running app. It leaves
/// once the server is no longer blocked. An answer that ends the session takes
/// it along with the app.
class BlockedServerPage extends ConsumerWidget {
  const BlockedServerPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isUnblocked = ref.watch(
      authStateProvider.select((state) => state is AuthLive),
    );
    if (isUnblocked) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _leave(context));
    }
    return AuthPages(onBack: () => Navigator.maybePop(context));
  }

  /// Also from below what was opened on top of it.
  void _leave(BuildContext context) {
    if (!context.mounted) return;
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) {
      Navigator.of(context).removeRoute(route);
    }
  }
}
