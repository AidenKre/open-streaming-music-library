part of '../session_service.dart';

/// Asks the server at [typed] for its public information. Null when the
/// address rule refuses [typed], which is then not asked. Nothing is saved.
Future<ServerAnswer?> _askServer(Ref ref, String typed) async {
  final usable = _usableAddresses(ref, typed);
  if (usable.isEmpty) return null;
  final clock = ref.read(clockProvider);
  final client = ref.read(unauthenticatedApiClientProvider);
  for (final address in usable) {
    late final SameHostRedirects redirects;
    final api = client(
      address,
    ).withTransport((inner) => redirects = SameHostRedirects(inner));
    final stopwatch = clock.stopwatch();
    try {
      final identity = await ServerIdentityApi(
        api: api,
      ).fetch(reportOffline: false);
      return ServerAnswered(
        stopwatch.elapsed,
        signupEnabled: identity.signupEnabled,
      );
    } on NetworkException {
      // Nothing answered, unless it passed on to another host.
      if (redirects.refusedTarget != null) break;
    } catch (_) {
      // Something answered there, so no other scheme is tried.
      break;
    }
  }
  return const ServerSilent();
}
