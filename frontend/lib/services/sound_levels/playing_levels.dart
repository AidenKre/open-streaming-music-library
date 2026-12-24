import 'package:frontend/models/sound_levels.dart';
import 'package:riverpod/riverpod.dart';

/// The levels of the track that plays, empty while they are unknown.
class PlayingLevels extends Notifier<LevelBuffer> {
  @override
  LevelBuffer build() => throw UnimplementedError();
}

/// The source runs only while this is listened to.
final playingLevelsProvider =
    NotifierProvider.autoDispose<PlayingLevels, LevelBuffer>(PlayingLevels.new);
