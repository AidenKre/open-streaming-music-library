import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:riverpod/riverpod.dart';

/// Whether the Uploads page is on screen. The upload manager polls the server's
/// item states only while it is true.
abstract interface class UploadsVisibility {
  ValueListenable<bool> get visible;
  void setVisible(bool value);
}

class NotifierUploadsVisibility implements UploadsVisibility {
  final _visible = ValueNotifier<bool>(false);

  @override
  ValueListenable<bool> get visible => _visible;

  @override
  void setVisible(bool value) => _visible.value = value;

  void dispose() => _visible.dispose();
}

/// Visible while the app is in front and the top page of the shown tab is
/// Uploads, or the files of an archive, which are opened from it. A page above
/// the tabs, such as the review, does not change the answer.
final uploadsVisibilityProvider = Provider<UploadsVisibility>((ref) {
  final visibility = NotifierUploadsVisibility();
  ref.onDispose(visibility.dispose);
  void follow() {
    final page = ref.read(navigationProvider).pages.lastOrNull;
    visibility.setVisible(
      ref.read(appIsInFrontProvider) &&
          (page is OpenUploads || page is OpenUploadChildren),
    );
  }

  ref
    ..listen(navigationProvider, (_, _) => follow())
    ..listen(appIsInFrontProvider, (_, _) => follow());
  follow();
  return visibility;
});
