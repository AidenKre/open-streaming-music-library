import 'package:frontend/models/server_file.dart';
import 'package:frontend/providers/providers.dart';
import 'package:riverpod/riverpod.dart';

/// What the local catalog knows of the server's file of one track (null when
/// the track is not synced). Injected into the preview's URI builder so the
/// playback model does no I/O.
final trackServerFileLookupProvider =
    Provider<Future<ServerFile?> Function(String trackUuid)>(
      (ref) =>
          (uuid) => ref.read(databaseProvider).serverFileOf(uuid),
    );
