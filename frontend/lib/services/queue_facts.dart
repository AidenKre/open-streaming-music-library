import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/models/ui/queue_origin.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/repositories/queue_facts_repository.dart';
import 'package:riverpod/riverpod.dart';

/// Where the queue that plays comes from. Null without one, and until it is
/// read.
final queueOriginProvider = Provider.autoDispose<QueueOrigin?>((ref) {
  final sessionId = ref.watch(_sessionIdProvider);
  return sessionId == null ? null : ref.watch(_originProvider(sessionId)).value;
});

final _sessionIdProvider = Provider.autoDispose<int?>(
  (ref) => ref.watch(queuePlayerProvider.select((s) => s.queue.sessionId)),
);

final _originProvider = StreamProvider.autoDispose.family<QueueOrigin?, int>(
  (ref, sessionId) =>
      ref.watch(queueFactsRepositoryProvider).watchOrigin(sessionId),
);

/// Where the tracks come from of a stored queue that nothing shows while
/// streams cannot be played. Null when there is none, and until it is read.
final waitingQueueOriginProvider = Provider.autoDispose<QueueOrigin?>((ref) {
  if (ref.watch(_sessionIdProvider) != null ||
      !ref.watch(streamsUnavailableNowProvider)) {
    return null;
  }
  return ref.watch(_savedOriginProvider).value;
});

final _savedOriginProvider = StreamProvider.autoDispose<QueueOrigin?>(
  (ref) => ref.watch(queueFactsRepositoryProvider).watchSavedOrigin(),
);

/// Whether the user added the current entry to the queue by hand, so that it is
/// not of [queueOriginProvider]. Null without a queue, and until it is read.
/// For a moment after a skip it is still that of the entry before.
final currentAddedByHandProvider = Provider.autoDispose<bool?>((ref) {
  final sessionId = ref.watch(_sessionIdProvider);
  return sessionId == null
      ? null
      : ref.watch(_addedByHandProvider(sessionId)).value;
});

/// By the queue alone, so that a skip keeps the last value until the next.
final _addedByHandProvider = StreamProvider.autoDispose.family<bool?, int>((
  ref,
  sessionId,
) {
  final itemId = ref.watch(queueCurrentItemIdProvider);
  return itemId == null
      ? Stream.value(null)
      : ref
            .watch(queueFactsRepositoryProvider)
            .watchAddedByHand(sessionId, itemId);
});

/// The tracks after the current one. Null without a queue, and until they are
/// read. For a moment after a skip they are still those of before it.
final tracksToComeProvider = Provider.autoDispose<TracksToCome?>((ref) {
  final sessionId = ref.watch(_sessionIdProvider);
  return sessionId == null
      ? null
      : ref.watch(_tracksToComeProvider(sessionId)).value;
});

/// By the queue alone, so that a skip keeps the last value until the next.
final _tracksToComeProvider = StreamProvider.autoDispose
    .family<TracksToCome?, int>((ref, sessionId) {
      final itemId = ref.watch(queueCurrentItemIdProvider);
      return itemId == null
          ? Stream.value(null)
          : ref
                .watch(queueFactsRepositoryProvider)
                .watchTracksToCome(sessionId, itemId);
    });

/// The track that a press on Next plays. Null when nothing follows, and until
/// it is read.
final nextTrackProvider = Provider.autoDispose<TrackUI?>((ref) {
  final from = ref.watch(
    queuePlayerProvider.select(
      (s) => (
        sessionId: s.queue.sessionId,
        itemId: s.queue.currentItemId,
        repeat: s.queue.repeatMode,
      ),
    ),
  );
  return ref.watch(_nextTrackProvider(from)).value;
});

/// By everything it depends on, so that a track that plays by now is never
/// given as the next one.
final _nextTrackProvider = StreamProvider.autoDispose
    .family<TrackUI?, ({int? sessionId, int? itemId, QueueRepeatMode repeat})>((
      ref,
      from,
    ) {
      final (:sessionId, :itemId, :repeat) = from;
      if (sessionId == null || itemId == null) return Stream.value(null);
      final codecs = ref.watch(codecSupportProvider);
      return ref
          .watch(queueFactsRepositoryProvider)
          .watchNextTrack(
            sessionId,
            itemId,
            repeat: repeat,
            playsOffline: ref.watch(streamsUnavailableNowProvider)
                ? codecs.playsDownload
                : null,
          );
    });
