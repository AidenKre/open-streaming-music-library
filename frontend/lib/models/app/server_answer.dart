import 'package:frontend/models/app/value_equal.dart';

/// What a server at a typed address said when asked for its public
/// information.
sealed class ServerAnswer extends ValueEqual {
  const ServerAnswer();
}

final class ServerAnswered extends ServerAnswer {
  const ServerAnswered(this.answerTime, {required this.signupEnabled});

  final Duration answerTime;

  /// Whether new accounts can be created there; null when the server does not
  /// say.
  final bool? signupEnabled;

  @override
  List<Object?> get fields => [answerTime, signupEnabled];
}

/// No public information came back.
final class ServerSilent extends ServerAnswer {
  const ServerSilent();

  @override
  List<Object?> get fields => const [];
}
