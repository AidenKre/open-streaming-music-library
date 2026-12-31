import 'package:frontend/api/api_client.dart';

/// The server's identity as read DIRECTLY from `/app/info`.
///
/// [authVersion] lets connect reject a server without accounts. It is read
/// here, straight from the response, because the pre-session probe bypasses
/// `appInfoProvider`'s cache; the typed feature-block parser
/// (`FeatureBlocks`) covers the other blocks, not `auth`/`server`.
class ServerIdentity {
  const ServerIdentity(
    this.instanceId, {
    this.authVersion,
    this.breakingChangeCount,
    this.signupEnabled,
  });

  /// `auth.version`; null when the server has no `auth` block (unknown,
  /// never 0).
  final int? authVersion;

  /// `auth.signup_enabled`; null when the server does not say.
  final bool? signupEnabled;

  /// Null: a legacy server without the `server` block.
  final String? instanceId;

  /// `server.breaking_change_count`; null when the server states no usable one.
  final int? breakingChangeCount;
}

/// Reads the server's identity straight from `/app/info`, one attempt, for
/// binding verification. Unlike `AppInfoService.load()` it
/// never reads or writes the prefs-cached blob (which is not per-server):
/// HTTP and network errors propagate so the caller stays unverified.
class ServerIdentityApi {
  ServerIdentityApi({required ApiClient api}) : _api = api;

  final ApiClient _api;

  /// [reportOffline] false: a transport failure does not fire the offline
  /// hook (a login attempt).
  Future<ServerIdentity> fetch({bool reportOffline = true}) async {
    final data = await _api.getJson(
      ['app', 'info'],
      policy: RetryPolicy.noRetry,
      triggerOfflineHook: reportOffline,
    );
    final auth = data['auth'];
    final signup = auth is Map ? auth['signup_enabled'] : null;
    final signupEnabled = signup is bool ? signup : null;
    final server = data['server'];
    if (server == null) {
      return ServerIdentity(null, signupEnabled: signupEnabled);
    }
    final instanceId = server is Map ? server['instance_id'] : null;
    if (instanceId is! String) {
      throw FormatException(
        '/app/info server.instance_id is not a string: $server',
      );
    }
    int? authVersion;
    if (auth != null) {
      final version = auth is Map ? auth['version'] : null;
      if (version is! int) {
        throw const FormatException('/app/info auth.version is not an integer');
      }
      authVersion = version;
    }
    final count = (server as Map)['breaking_change_count'];
    return ServerIdentity(
      instanceId,
      authVersion: authVersion,
      signupEnabled: signupEnabled,
      breakingChangeCount: count is int && count >= 0 ? count : null,
    );
  }
}
