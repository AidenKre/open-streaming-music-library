import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:riverpod/riverpod.dart';

@visibleForTesting
const screenChannel = MethodChannel('aiden_music/screen');

/// Keeps the screen on while [_sending] lists a file. A failed native call is
/// logged and never reaches the uploads.
class UploadScreenAwake {
  UploadScreenAwake(this._sending) {
    _sending.addListener(_update);
    _update();
  }

  final ValueListenable<Map<String, int>> _sending;
  bool _on = false;
  bool _offFailed = false;

  void _update() => _switch(_sending.value.isNotEmpty);

  void dispose() {
    _sending.removeListener(_update);
    if (_offFailed) unawaited(_call(false));
    _switch(false);
  }

  void _switch(bool on) {
    if (on == _on) return;
    _on = on;
    unawaited(_call(on));
  }

  Future<void> _call(bool on) async {
    try {
      await screenChannel.invokeMethod<void>('keepScreenOn', on);
      if (!on) _offFailed = false;
    } catch (e) {
      if (!on) _offFailed = true;
      developer.log(
        'screen setting not changed: ${e.runtimeType}',
        name: 'UploadScreenAwake',
      );
    }
  }
}

/// The scope's screen setting, on iPhone and iPad only; off again when the
/// scope is disposed.
final uploadScreenAwakeProvider = Provider<UploadScreenAwake?>((ref) {
  if (defaultTargetPlatform != TargetPlatform.iOS) return null;
  final awake = UploadScreenAwake(ref.read(uploadManagerProvider).progress);
  ref.onDispose(awake.dispose);
  return awake;
});
