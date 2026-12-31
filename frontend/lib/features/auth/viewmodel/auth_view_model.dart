import 'package:frontend/features/auth/viewmodel/auth_commands.dart';
import 'package:frontend/features/auth/viewmodel/auth_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

/// The session before the app is open, and what ends or blocks it. The rules
/// are those of `SessionService`; this calls them and says where they lead.
class AuthViewModel extends ViewModel<AuthState> implements AuthCommands {
  @override
  AuthState build() => throw UnimplementedError();

  @override
  Future<void> connect(String address) => throw UnimplementedError();

  @override
  Future<void> signIn(String username, String password) =>
      throw UnimplementedError();

  @override
  Future<void> register(
    String username,
    String password,
    String confirmation,
  ) => throw UnimplementedError();

  @override
  void pressCreateAccount() => throw UnimplementedError();

  @override
  void pressHaveAccount() => throw UnimplementedError();

  @override
  void changeServer() => throw UnimplementedError();

  @override
  Future<void> logOut() => throw UnimplementedError();

  @override
  Future<void> logOutKeepingUnsent() => throw UnimplementedError();

  @override
  Future<void> disconnect() => throw UnimplementedError();

  @override
  Future<void> reset() => throw UnimplementedError();

  @override
  Future<void> tryAgain() => throw UnimplementedError();

  @override
  Future<void> logInAgain() => throw UnimplementedError();

  @override
  Future<void> acknowledgeReset() => throw UnimplementedError();
}

final authStateProvider = NotifierProvider<AuthViewModel, AuthState>(
  AuthViewModel.new,
);

final authCommandsProvider = Provider<AuthCommands>(
  (ref) => ref.watch(authStateProvider.notifier),
);
