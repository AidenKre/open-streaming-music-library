import 'package:frontend/models/app/value_equal.dart';

/// The sound the engine plays, for what reads it beside the player.
final class PlayingSound extends ValueEqual {
  const PlayingSound({
    required this.id,
    required this.itemId,
    required this.trackUuid,
    required this.address,
  });

  /// Another one for each change of track or address and each jump of the
  /// position.
  final int id;

  /// The queue item.
  final int itemId;
  final String trackUuid;

  /// The file or the stream. It can hold the media token: never log it.
  final Uri address;

  @override
  List<Object?> get fields => [id, itemId, trackUuid, address];

  @override
  String toString() => 'PlayingSound(#$id, item $itemId)';
}
