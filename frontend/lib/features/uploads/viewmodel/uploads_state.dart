import 'package:frontend/features/uploads/viewmodel/upload_storage_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/upload_item_state.dart';

/// The list of the Uploads page, but for its rows: each is read by its place
/// in the list.
class UploadsState extends ValueEqual {
  UploadsState({
    required this.status,
    required this.filter,
    List<UploadChip> chips = const [],
    this.rowCount,
    this.asksToKeepAppOpen = false,
    List<String> waitingLines = const [],
    this.offReason,
    this.storage,
  }) : chips = List.unmodifiable(chips),
       waitingLines = List.unmodifiable(waitingLines);

  /// Of the rows under [filter].
  final LoadStatus status;

  /// The chosen chip. Another one is another list, which starts at its top.
  final UploadFilter filter;

  /// Empty until the uploads are counted.
  final List<UploadChip> chips;

  /// How many rows are under [filter]; null until they are counted.
  final int? rowCount;

  /// Whether files of this device are being uploaded or wait for it, on a
  /// device that may stop an app that is not in front.
  final bool asksToKeepAppOpen;

  /// When the server removes what waits for review, how many files it has still
  /// to check, and whether it is too busy to do that soon; empty while there is
  /// nothing to say.
  final List<String> waitingLines;

  /// Why what needs the server is off now; null when it is on.
  final String? offReason;

  /// The storage-limit card; null while it has no line.
  final UploadStorageState? storage;

  @override
  List<Object?> get fields => [
    status,
    filter,
    chips,
    rowCount,
    asksToKeepAppOpen,
    waitingLines,
    offReason,
    storage,
  ];
}

class UploadChip extends ValueEqual {
  const UploadChip(this.filter, {required this.count, required this.isChosen});

  final UploadFilter filter;
  final int count;
  final bool isChosen;

  @override
  List<Object?> get fields => [filter, count, isChosen];
}

/// Where a row is: its [index], from 0, among those under [filter].
typedef UploadRowPlace = ({UploadFilter filter, int index});

/// What stands at an [UploadRowPlace].
sealed class UploadRowSlot extends ValueEqual {
  const UploadRowSlot();
}

final class UploadRowLoading extends UploadRowSlot {
  const UploadRowLoading();

  @override
  List<Object?> get fields => const [];
}

/// The row could not be read. The page's Try again reads it once more.
final class UploadRowUnreadable extends UploadRowSlot {
  const UploadRowUnreadable();

  @override
  List<Object?> get fields => const [];
}

final class UploadRowReady extends UploadRowSlot {
  UploadRowReady({
    required this.id,
    required this.name,
    required this.state,
    required this.statusText,
    required this.detailText,
    required this.sizeText,
    required this.isSending,
    required this.needsAttention,
    required List<UploadRowButton> buttons,
  }) : buttons = List.unmodifiable(buttons);

  final String id;
  final String name;
  final UploadItemState state;
  final String statusText;

  /// What went wrong or what to do; null when there is nothing to say.
  final String? detailText;

  /// Null: unknown.
  final String? sizeText;

  /// Its bytes are on their way: how many is told apart from the row, so that
  /// a chunk redraws nothing else.
  final bool isSending;
  final bool needsAttention;
  final List<UploadRowButton> buttons;

  @override
  List<Object?> get fields => [
    id,
    name,
    state,
    statusText,
    detailText,
    sizeText,
    isSending,
    needsAttention,
    buttons,
  ];
}

/// What a row can offer, in the order it is drawn.
enum UploadRowAction {
  reviewTags,
  retry,
  reselectFile,
  showFiles,
  uploadAnyway,
  showFile,
  cancel,
  dismiss,
}

class UploadRowButton extends ValueEqual {
  const UploadRowButton(this.action, {required this.isOn});

  final UploadRowAction action;

  /// Off only while the server is needed and cannot be used.
  final bool isOn;

  @override
  List<Object?> get fields => [action, isOn];
}

/// How much of a row that is sending has been sent.
class UploadSent extends ValueEqual {
  const UploadSent({required this.sizeText, required this.fraction});

  /// "3.0 MB of 10.0 MB"; null while nothing of it is known.
  final String? sizeText;

  /// From 0 to 1; null while unknown.
  final double? fraction;

  @override
  List<Object?> get fields => [sizeText, fraction];
}
