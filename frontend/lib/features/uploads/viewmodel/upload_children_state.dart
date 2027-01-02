import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/upload_item_state.dart';

const archiveFilesFailedMessage = "Couldn't load the files in this archive.";
const archiveFilesPageFailedMessage = "Couldn't load more files.";

/// The files of one unpacked archive.
class UploadChildrenState extends ValueEqual {
  UploadChildrenState({
    required this.archiveName,
    required this.status,
    required List<UploadChildEntry> files,
    required this.nextPage,
    required this.countsText,
    required this.canUseServer,
    required this.offReason,
  }) : files = List.unmodifiable(files);

  /// Null while unknown.
  final String? archiveName;

  /// Whether [files] can be shown.
  final LoadStatus status;

  /// Those read so far, in the archive's order.
  final List<UploadChildEntry> files;

  /// Loading while there are more files than [files], or why they could not be
  /// read; null once every file is listed.
  final LoadStatus? nextPage;

  /// "3 files · 2 imported · …"; null until every file is listed.
  final String? countsText;

  /// Whether Review tags is on.
  final bool canUseServer;

  /// Why it is off; null when it is on, and while unknown.
  final String? offReason;

  @override
  List<Object?> get fields => [
    archiveName,
    status,
    files,
    nextPage,
    countsText,
    canUseServer,
    offReason,
  ];
}

class UploadChildEntry extends ValueEqual {
  const UploadChildEntry({
    required this.id,
    required this.name,
    required this.state,
    required this.statusText,
    required this.detailText,
    required this.needsAttention,
    required this.offersReview,
  });

  final String id;
  final String name;
  final UploadItemState state;
  final String statusText;

  /// Null: [statusText] says it all.
  final String? detailText;
  final bool needsAttention;
  final bool offersReview;

  @override
  List<Object?> get fields => [
    id,
    name,
    state,
    statusText,
    detailText,
    needsAttention,
    offersReview,
  ];
}
