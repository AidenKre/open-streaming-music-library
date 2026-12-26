import 'package:frontend/services/uploads/upload_source.dart';

/// What the server is told of a file before its bytes are sent.
abstract class AnnouncedUpload {
  const AnnouncedUpload({
    required this.itemUuid,
    required this.batchUuid,
    required this.selectionIndex,
    required this.displayName,
  });

  final String itemUuid;
  final String batchUuid;

  /// The file's place in its batch.
  final int selectionIndex;
  final String displayName;

  /// Null when the source must be selected again.
  UploadSourceDescriptor? get descriptor;
}
