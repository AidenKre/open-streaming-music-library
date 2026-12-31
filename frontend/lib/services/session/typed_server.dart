part of '../session_service.dart';

/// Asks the server at [typed] for its public information. Null when the
/// address rule refuses [typed], which is then not asked. Nothing is saved.
Future<ServerAnswer?> _askServer(Ref ref, String typed) async {
  final usable = _usableAddresses(ref, typed);
  if (usable.isEmpty) return null;
  final clock = ref.read(clockProvider);
  final answer = await _atFirstAnswering<ServerAnswer>(ref, usable, (
    api,
    redirects,
  ) async {
    final stopwatch = clock.stopwatch();
    try {
      final identity = await ServerIdentityApi(
        api: api,
      ).fetch(reportOffline: false);
      return ServerAnswered(
        stopwatch.elapsed,
        signupEnabled: identity.signupEnabled,
      );
    } catch (e) {
      // Where something answered, no other scheme is tried.
      return redirects.nothingAnswered(e) ? null : const ServerSilent();
    }
  });
  return answer ?? const ServerSilent();
}
