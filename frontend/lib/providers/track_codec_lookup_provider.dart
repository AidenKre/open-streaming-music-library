import 'package:frontend/providers/providers.dart';
import 'package:riverpod/riverpod.dart';

/// The source codec of one track in the local catalog (null when unknown or
/// not synced). A single-track read, not a membership query; injected into
/// the preview's URI builder so the playback model does no I/O.
final trackSourceCodecLookupProvider =
    Provider<Future<String?> Function(String trackUuid)>(
      (ref) =>
          (uuid) async =>
              (await ref.read(browseRepositoryProvider).getTrack(uuid))?.codec,
    );
