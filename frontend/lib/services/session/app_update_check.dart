import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/server_identity_api.dart';
import 'package:frontend/models/app_number.dart';
import 'package:riverpod/riverpod.dart';

/// Whether a server stating [serverMinimum] needs a newer app than this one.
bool needsNewerApp(int? serverMinimum) =>
    serverMinimum != null && serverMinimum > appNumber;

/// This server needs a newer app; false until its identity has been read.
final serverNeedsNewerAppProvider = NotifierProvider<ServerNeedsNewerApp, bool>(
  ServerNeedsNewerApp.new,
);

class ServerNeedsNewerApp extends Notifier<bool> {
  @override
  bool build() => false;

  /// The server's latest answer; null states no minimum.
  void serverStated(int? minimum) => state = needsNewerApp(minimum);
}

/// [ServerIdentityApi.fetch], noting whether the server needs a newer app.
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
        .read(serverNeedsNewerAppProvider.notifier)
        .serverStated(identity.minAppNumber);
  }
  return identity;
}
