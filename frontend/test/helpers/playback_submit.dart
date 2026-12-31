import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/library_actions.dart';

/// Test shorthands for the request shapes the removed QueuePlayer (then
/// AudioCoordinator) entry points built. Each submits through
/// [PlaybackRequests] and rethrows a Failed outcome, as those entry points did.
Future<void> _submit(ProviderContainer c, PlaybackRequest request) async =>
    _rethrow(await c.read(playbackRequestsProvider).submit(request));

void _rethrow(PlaybackOutcome outcome) {
  if (outcome is Failed) {
    Error.throwWithStackTrace(outcome.error, StackTrace.current);
  }
}

Future<void> play(ProviderContainer c, TrackUI track) =>
    _submit(c, PlayList([track.uuidId], 0, const ListSource('single')));

/// A tap on [track] in the list of [album].
Future<void> playFromAlbum(
  ProviderContainer c,
  AlbumScope album,
  TrackUI track,
) async => _rethrow(
  await c.read(libraryActionsProvider).playFrom(ListQuery.album(album), track),
);

Future<void> playFromTrackList(
  ProviderContainer c,
  List<String> uuids,
  TrackUI startTrack, {
  required String sourceType,
}) => _submit(
  c,
  PlayList(
    uuids,
    max(0, uuids.indexOf(startTrack.uuidId)),
    ListSource(sourceType),
  ),
);

Future<void> playNext(ProviderContainer c, List<TrackUI> tracks) => _submit(
  c,
  Enqueue([for (final t in tracks) t.uuidId], EnqueuePosition.next),
);

Future<void> addToQueue(ProviderContainer c, List<TrackUI> tracks) => _submit(
  c,
  Enqueue([for (final t in tracks) t.uuidId], EnqueuePosition.end),
);
