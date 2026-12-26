import 'dart:async';

import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playing_sound.dart';

/// Tells what the engine plays, with another [PlayingSound.id] whenever it is
/// another source, another address or after a jump of the position, which a
/// step back of more than a second is too.
class PlayingSoundPublisher {
  final _changes = StreamController<PlayingSound?>.broadcast();
  PlayingSound? _current;
  (int sourceId, Uri address, int jumps)? _madeOf;
  int _lastId = 0;
  int _jumps = 0;
  Duration _position = Duration.zero;
  static const _stepBack = Duration(seconds: 1);

  PlayingSound? get current => _current;
  Stream<PlayingSound?> get changes => _changes.stream;

  /// The position was moved by something else than playing. It is published
  /// with the next [settledOn].
  void jumped() => _jumps++;

  void settledOn(EngineSourceIdentity source, Uri address, Duration position) {
    // A loop, or the first position of a new track, which its report can carry
    // over from the one before.
    if (_position - position > _stepBack) jumped();
    _position = position;
    final madeOf = (source.sourceId, address, _jumps);
    if (madeOf == _madeOf) return;
    _madeOf = madeOf;
    _publish(
      PlayingSound(
        id: ++_lastId,
        itemId: source.itemId,
        trackUuid: source.trackUuid,
        address: address,
      ),
    );
  }

  void settledOnNothing() {
    _position = Duration.zero;
    if (_madeOf == null) return;
    _madeOf = null;
    _publish(null);
  }

  void _publish(PlayingSound? sound) => _changes.add(_current = sound);

  void dispose() => unawaited(_changes.close());
}
