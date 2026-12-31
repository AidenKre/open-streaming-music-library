import 'dart:async';

import 'package:frontend/features/upload_review/viewmodel/upload_review_state.dart';
import 'package:frontend/services/uploads/upload_review.dart';
import 'package:frontend/services/uploads/upload_review_rules.dart';
import 'package:riverpod/riverpod.dart';

/// The picture inside the file on screen, which is asked for once while the
/// file is shown.
class ReviewPicture {
  ReviewPicture(this._ref, {required void Function() onLoaded})
    : _onLoaded = onLoaded;

  final Ref _ref;
  final void Function() _onLoaded;

  /// Null while it loads, and when there is none.
  UploadPicture? shown;
  String? _askedFor;

  /// Another file is on screen.
  void drop() {
    shown = null;
    _askedFor = null;
  }

  /// Asks for the picture of [file] as soon as the server can give it.
  void show(ReviewItemView? file) {
    if (file == null || !file.canPreview || file.itemUuid == _askedFor) return;
    _askedFor = file.itemUuid;
    unawaited(_load(file.itemUuid));
  }

  Future<void> _load(String uuid) async {
    final bytes = await _ref.read(uploadReviewProvider).pictureOf(uuid);
    if (!_ref.mounted || bytes == null || uuid != _askedFor) return;
    shown = UploadPicture(uuid, bytes);
    _onLoaded();
  }
}
