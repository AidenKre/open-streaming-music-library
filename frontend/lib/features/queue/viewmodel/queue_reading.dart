import 'package:frontend/features/queue/viewmodel/queue_state.dart';
import 'package:frontend/models/ui/queue_origin.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/repositories/queue_facts_repository.dart';
import 'package:frontend/services/queue_facts.dart';
import 'package:riverpod/riverpod.dart';

/// What the app knows now of the queue as a whole.
typedef QueueReading = ({
  int currentPlayPosition,
  int? followingCount,
  TracksToCome? toCome,
  QueueOrigin? origin,
  QueueOrigin? waitingFrom,
  bool isShuffled,

  /// Whether only what is on this device plays.
  bool onlyDownloadsPlay,
  CodecSupport codecs,
});

/// Beside the rows the one provider a view model watches. Each place has its
/// own, so that no change reaches a list that is not drawn while another one is
/// (see `keepWhileOpen`).
final queueReadingProvider = Provider.autoDispose
    .family<QueueReading, QueuePlacement>(
      (ref, _) => (
        currentPlayPosition: ref.watch(queueCurrentPlayPositionProvider),
        followingCount: ref.watch(queueFollowingCountProvider),
        toCome: ref.watch(tracksToComeProvider),
        origin: ref.watch(queueOriginProvider),
        waitingFrom: ref.watch(waitingQueueOriginProvider),
        isShuffled: ref.watch(shuffleProvider),
        onlyDownloadsPlay: ref.watch(streamsUnavailableNowProvider),
        codecs: ref.watch(codecSupportProvider),
      ),
    );
