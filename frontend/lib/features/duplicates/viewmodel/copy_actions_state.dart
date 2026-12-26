import 'package:frontend/features/duplicates/viewmodel/duplicates_state.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/bit_depth_text.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/ui/track_ui.dart';

/// What can be done with the two copies of the pair on screen.
final class CopyActionsState extends ValueEqual {
  CopyActionsState({
    required Map<String, CopyActions> copies,
    required this.offersDelete,
    required this.canDelete,
    required this.deleteStatus,
  }) : copies = Map.unmodifiable(copies);

  /// By `DuplicateCopy.id`; empty without a pair.
  final Map<String, CopyActions> copies;

  /// Whether the server lets people delete tracks and can be reached.
  final bool offersDelete;

  /// Holds for both copies: once one is being deleted or was, the other may be
  /// the last.
  final bool canDelete;

  /// How the last deletion of either copy stands; null when there was none.
  final String? deleteStatus;

  @override
  List<Object?> get fields => [copies, offersDelete, canDelete, deleteStatus];
}

final class CopyActions extends ValueEqual {
  const CopyActions({
    required this.track,
    required this.preview,
    required this.canPreview,
  });

  /// The copy in the library on this device, with the size and the bit depth of
  /// its file on the server. Null while it is not there, and then its tags
  /// cannot be edited.
  final TrackUI? track;

  /// Without a source unless it is this copy that is previewed.
  final PreviewState preview;

  /// Whether the copy can be played, or paused.
  final bool canPreview;

  @override
  List<Object?> get fields => [track, preview, canPreview];
}

/// The bit depth and the size of the file of [own], each only when it is
/// known, and marked only when that of [other] is known and reads otherwise.
List<DuplicateFact> fileFactsOf(TrackUI? own, TrackUI? other) {
  DuplicateFact fact(String label, String value, String? otherValue) =>
      DuplicateFact(
        label: label,
        value: value,
        isDifferent: otherValue != null && otherValue != value,
      );
  String? bits(TrackUI? track) => switch (track?.bitDepth) {
    null => null,
    final bits => formatBitDepth(bits),
  };
  String? size(TrackUI? track) => switch (track?.masterSizeBytes) {
    null => null,
    final bytes => formatBytesBriefly(bytes),
  };
  return [
    if (bits(own) case final value?) fact('Bit depth', value, bits(other)),
    if (size(own) case final value?) fact('Size', value, size(other)),
  ];
}
