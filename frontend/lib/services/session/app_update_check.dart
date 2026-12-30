import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/server_identity_api.dart';
import 'package:frontend/models/breaking_change_count.dart';
import 'package:riverpod/riverpod.dart';

/// Which side must be updated before the app and this server fit together.
enum UpdateNeeded { none, app, server }

/// Null (the server states no count) is unknown, so nothing is asked for.
UpdateNeeded updateNeeded(int? serverCount) => switch (serverCount) {
  null || breakingChangeCount => UpdateNeeded.none,
  > breakingChangeCount => UpdateNeeded.app,
  _ => UpdateNeeded.server,
};

/// [UpdateNeeded.none] until a server's identity has been read.
final updateNeededProvider =
    NotifierProvider<UpdateNeededNotifier, UpdateNeeded>(
      UpdateNeededNotifier.new,
    );

class UpdateNeededNotifier extends Notifier<UpdateNeeded> {
  @override
  UpdateNeeded build() => UpdateNeeded.none;

  /// The server's latest answer; null states no count.
  void serverStated(int? count) => state = updateNeeded(count);
}

/// [ServerIdentityApi.fetch], noting whether one side needs an update.
Future<ServerIdentity> readServerIdentity(
  Ref ref,
  ApiClient api, {
  required bool reportOffline,
}) async {
  final identity = await ServerIdentityApi(
    api: api,
  ).fetch(reportOffline: reportOffline);
  if (ref.mounted) {
    ref
        .read(updateNeededProvider.notifier)
        .serverStated(identity.breakingChangeCount);
  }
  return identity;
}
