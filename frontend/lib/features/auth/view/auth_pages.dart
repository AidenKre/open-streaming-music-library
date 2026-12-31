import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/features/auth/view/auth_ground.dart';
import 'package:frontend/features/auth/view/auth_state_page.dart';
import 'package:frontend/features/auth/view/auth_state_pages.dart';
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
      hasPatches: switch (state) {
        AuthConnect() ||
        AuthSignIn(isCreatingAccount: true) ||
        AuthLive() => false,
        _ => true,
      },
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
        AuthStarting() => const AuthStatePage(
          title: 'Starting',
          message: 'Reading your saved session.',
        ),
        AuthCredentialsUnreadable() => unreadableSignInPage(commands),
        AuthLaunchFailed() => launchFailedPage(commands),
        AuthDatabaseOlder() => olderDataPage(commands),
        AuthDatabaseNewer() => newerDataPage(commands),
        AuthResetting() => const AuthStatePage(
          title: 'Resetting',
          message: 'Removing the data on this device.',
        ),
        AuthSigningOut() => const AuthStatePage(
          title: 'Signing out',
          message: 'Ending the session on this device.',
        ),
        final AuthResetIncomplete page => resetIncompletePage(page, commands),
        final AuthBlocked page => blockedPage(page, commands),
        AuthLive() => const SizedBox.shrink(),
      },
    );
  }
}
