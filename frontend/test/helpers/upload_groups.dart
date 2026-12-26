import 'package:frontend/models/upload_group.dart';
import 'package:frontend/models/upload_item_state.dart';

/// The list's counts where every row is told apart by its state alone.
Map<UploadGroup, int> groupsByState(Map<UploadItemState, int> byState) => {
  for (final MapEntry(key: state, value: n) in byState.entries)
    SameStateUploads(state): n,
};
