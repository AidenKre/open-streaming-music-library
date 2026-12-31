import 'package:drift/drift.dart';
import 'package:frontend/models/app/value_equal.dart';

/// What the files of an album's tracks on the server have in common. A fact
/// that is not known for every track, or that differs between them, is null.
final class AlbumFileFacts extends ValueEqual {
  const AlbumFileFacts({required this.codec, required this.masterSizeBytes});

  /// The codec all tracks have.
  final String? codec;

  /// The size of all files together.
  final int? masterSizeBytes;

  factory AlbumFileFacts.fromQueryRow(QueryRow row) => AlbumFileFacts(
    codec: row.readNullable<String>('codec'),
    masterSizeBytes: row.readNullable<int>('master_size_bytes'),
  );

  @override
  List<Object?> get fields => [codec, masterSizeBytes];
}
