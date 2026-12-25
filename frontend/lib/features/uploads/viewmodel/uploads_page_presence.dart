import 'dart:async';

import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:frontend/services/uploads/uploads_visibility.dart';
import 'package:riverpod/riverpod.dart';

/// Whether some place shows the Uploads page while the app is in front. It
/// outlives a new build of the view model, which would else hide the page.
class UploadsPagePresence {
  UploadsPagePresence._(this._visibility, this._onShown);

  final UploadsVisibility _visibility;
  final void Function() _onShown;
  final _pages = <Object>{};
  bool _isInFront = false;

  void setPageVisible(Object page, {required bool isVisible}) {
    isVisible ? _pages.add(page) : _pages.remove(page);
    _tell();
  }

  void _setInFront(bool isInFront) {
    _isInFront = isInFront;
    _tell();
  }

  void _tell() {
    final isVisible = _isInFront && _pages.isNotEmpty;
    if (isVisible == _visibility.visible.value) return;
    _visibility.setVisible(isVisible);
    if (isVisible) _onShown();
  }
}

final uploadsPagePresenceProvider = Provider.autoDispose<UploadsPagePresence>((
  ref,
) {
  final visibility = ref.watch(uploadsVisibilityProvider);
  final usage = ref.watch(uploadUsageProvider.notifier);
  final presence = UploadsPagePresence._(
    visibility,
    () => unawaited(usage.refresh()),
  );
  ref
    ..listen(
      appIsInFrontProvider,
      (_, isInFront) => presence._setInFront(isInFront),
      fireImmediately: true,
    )
    ..onDispose(() => visibility.setVisible(false));
  return presence;
});
