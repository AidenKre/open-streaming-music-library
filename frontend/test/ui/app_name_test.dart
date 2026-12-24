import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/main.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_service_bridge.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';
import 'package:frontend/ui/design/app_mark.dart';

import '../helpers/devices.dart';
import '../helpers/pump_app.dart';
import 'shell/signed_in_stage.dart';

late SignedInStage _stage;

void main() {
  _stage = SignedInStage();
  _nameTests();
}

class _NoRecovery extends RecoveryService {
  _NoRecovery(super.ref);

  @override
  Future<void> runFor(RecoveryTrigger trigger) async {}
}

void _nameTests() {
  testWidgets('the app has one name: its title, and in the top bar of a wide '
      'window the lettering in lower case that is read out as written', (
    tester,
  ) async {
    await _stage.show(
      tester,
      size: desktopWindow,
      home: const Frontend(),
      overrides: [
        audioServiceProvider.overrideWithValue(AudioServiceBridge()),
        recoveryServiceProvider.overrideWith(_NoRecovery.new),
        capabilitiesProvider.overrideWithValue(iPhoneDevice),
      ],
    );
    final app = tester.widget<MaterialApp>(
      find.descendant(
        of: find.byType(Frontend),
        matching: find.byType(MaterialApp),
      ),
    );
    expect(app.title, 'Aiden Music');
    expect(
      tester.widget<AppMark>(find.byType(AppMark)),
      isA<AppMark>()
          .having((mark) => mark.lettering, 'lettering', 'aiden music')
          .having((mark) => mark.label, 'label', 'Aiden Music'),
    );
    await teardownTree(tester);
  });
}
