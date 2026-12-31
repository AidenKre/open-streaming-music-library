import 'dart:async';
import 'dart:ui' show AppLifecycleState;

import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/history/listen_recorder.dart';
import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';
import 'package:riverpod/riverpod.dart';

/// The one place app lifecycle changes reach the models; the app's
/// binding observer only forwards. App lifecycle is not player lifecycle:
/// backgrounding never pauses or stops playback.
///
/// * The history poll runs only in the foreground ([_isInFront]).
/// * Resuming runs app-resume recovery, which also sends the edits the server
///   refused with a sentence again.
/// * A started listen recorder checkpoints when the app leaves the
///   foreground; none is built from here.
class AppLifecycleService {
  AppLifecycleService(this._ref);
  final Ref _ref;

  void changed(AppLifecycleState state) {
    final isInFront = _isInFront(state, _ref.read(capabilitiesProvider));
    _ref.read(historySyncTriggersProvider).setForeground(isInFront);
    _ref.read(appIsInFrontProvider.notifier).changed(isInFront);
    if (state == AppLifecycleState.resumed) {
      // Before the recovery, whose sync sends the edits.
      if (_ref.exists(editOutboxProvider)) {
        _ref.read(editOutboxProvider).releaseHeld();
      }
      unawaited(
        _ref.read(recoveryServiceProvider).runFor(RecoveryTrigger.appResume),
      );
    }
    if (_ref.exists(listenRecorderProvider)) {
      unawaited(_ref.read(listenRecorderProvider).appLifecycleChanged(state));
    }
  }
}

/// On desktop a visible window without focus (`inactive`) still counts as
/// foreground: only a hidden window is background there. On mobile `inactive`
/// is a transient interruption (shade, app switcher, call) and is background.
/// A null [state] is one the system has not told yet.
bool _isInFront(AppLifecycleState? state, Capabilities device) =>
    switch (state) {
      null => device.startsInFront,
      AppLifecycleState.resumed => true,
      AppLifecycleState.inactive => device.unfocusedWindowIsInFront,
      AppLifecycleState.hidden ||
      AppLifecycleState.paused ||
      AppLifecycleState.detached => false,
    };

/// What the system had said of the app when this scope was built, null when
/// nothing yet.
final appLifecycleAtStartProvider = Provider<AppLifecycleState?>((_) => null);

/// Whether the app is in the foreground, as [AppLifecycleService] tells it.
class AppIsInFront extends Notifier<bool> {
  @override
  bool build() => _isInFront(
    ref.read(appLifecycleAtStartProvider),
    ref.read(capabilitiesProvider),
  );

  void changed(bool isInFront) => state = isInFront;
}

final appIsInFrontProvider = NotifierProvider<AppIsInFront, bool>(
  AppIsInFront.new,
);

final appLifecycleServiceProvider = Provider<AppLifecycleService>(
  AppLifecycleService.new,
);
