import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/value_equal.dart';

/// Shown in place of an album that the library does not have (any more).
const exampleGoneMessage = 'This album is no longer in your library.';

/// Shown when the album could not be read.
const exampleLoadFailedMessage = "Couldn't load this album.";

final class ExampleState extends ValueEqual {
  const ExampleState({
    required this.status,
    this.title,
    this.artist,
    this.trackCount,
  });

  /// Ready once the album has been read. An [EmptyStatus] with
  /// [exampleGoneMessage] when the library does not have it, an [ErrorStatus]
  /// with [exampleLoadFailedMessage], which can be retried, when nothing could
  /// be read.
  final LoadStatus status;

  /// As a person reads it: an album without a name has its stand-in here. Null
  /// while [status] is not ready, as are the others.
  final String? title;

  /// Null too when it is not known.
  final String? artist;
  final int? trackCount;

  @override
  List<Object?> get fields => [status, title, artist, trackCount];
}
