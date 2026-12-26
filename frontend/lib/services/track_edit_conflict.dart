import 'dart:developer' as developer;

import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/client_track_dto.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/edit_refusals.dart';
import 'package:riverpod/riverpod.dart';

/// The server has another version of the track than [row] was sent on, as
/// [refusal] says. When that has every value of the edit, it is the edit's own,
/// whose answer was lost (our transport's retry can cause this), or one like
/// it: the row is settled, as is a write of the file alone that changed the
/// version only. One whose tags are all as before the edit is sent on that
/// version. Else the row is in conflict, and the version read here is stored,
/// so the person sees what they are asked about. Throws when the server cannot
/// be asked now: the row then stays as it was sent. Returns whether the row is
/// to be sent once more, and the server's track when the row is settled with
/// it.
Future<({bool sendAgain, ClientTrackDto? saved})> recordTrackConflict(
  PendingEdit row,
  ApiException refusal,
  String bindingToken, {
  required AppDatabase db,
  required TracksApi api,
  required ServerBindingRepository binding,
  required Ref ref,
}) async {
  ClientTrackDto? read;
  try {
    read = await api.getTrack(row.uuidId!);
  } on ApiException catch (e) {
    if (editRefusalOf(e) is EditWaits) rethrow;
  }
  final server = read;
  // A master-file edit the server refused while it waited: equal database
  // values do not show the file was written, so the person resolves it.
  final mayBeUnwritten =
      EditWriteMode.fromWire(row.writeMode) == EditWriteMode.dbAndMaster &&
      row.rejectionReason != null;
  if (server != null &&
      !mayBeUnwritten &&
      (row.isSavedIn(server) || await db.isFileAloneRewritten(row, server))) {
    await binding.runFenced(
      bindingToken,
      () => db.settleSavedTrackEdit(row, server),
    );
    developer.log(
      '409 was our own applied edit — resolved: ${row.uuidId}',
      name: 'EditOutbox',
    );
    return (sendAgain: false, saved: server);
  }
  final sync = ref.read(trackSyncProvider.notifier);
  final sendAgain = await binding.runFenced(bindingToken, () async {
    if (server != null && await db.buildEditOn(row, server)) {
      await sync.storeTrack(bindingToken, server);
      return true;
    }
    // In conflict first: the stored version must not be taken for one the
    // edit made while it still counts as under way.
    await db.setTrackEditInConflict(
      row.id,
      server?.revision ?? _serverRevisionFrom(refusal),
    );
    if (server != null) await sync.storeTrack(bindingToken, server);
    return false;
  });
  return (sendAgain: sendAgain, saved: null);
}

int? _serverRevisionFrom(ApiException e) {
  final revision = e.details?['current_revision'];
  return revision is int ? revision : null;
}

/// Whether the server gives the track [uuid] now, or says that it is gone.
Future<bool> isTrackGiven(TracksApi api, String uuid) async {
  try {
    await api.getTrack(uuid);
  } on ApiException catch (e) {
    return e.isGoneOnServer;
  } on NetworkException {
    return false;
  }
  return true;
}
