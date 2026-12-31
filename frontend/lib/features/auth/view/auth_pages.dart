import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/features/auth/view/auth_ground.dart';
import 'package:frontend/features/auth/view/connect_page.dart';
import 'package:frontend/features/auth/view/create_account_page.dart';
import 'package:frontend/features/auth/view/sign_in_page.dart';

/// The pages before the app is open: what the state of the session calls for,
/// over rain.
class AuthPages extends ConsumerWidget {
  const AuthPages({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(authStateProvider);
    final commands = ref.watch(authCommandsProvider);
    return AuthGround(
      isRaining: ref.watch(authRainProvider),
      hasPatches: state is AuthSignIn && !state.isCreatingAccount,
      child: switch (state) {
        final AuthConnect page => ConnectPage(
          page,
          commands: commands,
          times: ref.watch(authTimesProvider),
        ),
        AuthSignIn(isCreatingAccount: true) => CreateAccountPage(
          state,
          commands: commands,
        ),
        final AuthSignIn page => SignInPage(page, commands: commands),
        AuthStarting() ||
        AuthCredentialsUnreadable() ||
        AuthLaunchFailed() ||
        AuthDatabaseOlder() ||
        AuthDatabaseNewer() ||
        AuthResetting() ||
        AuthSigningOut() ||
        AuthResetIncomplete() ||
        AuthLive() ||
        AuthBlocked() => const SizedBox.shrink(),
      },
    );
  }
}
