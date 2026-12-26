// Which server the gate takes for the one that the device is tied to.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/server_binding_gate.dart';

import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';

void main() {
  _identityTests();
}

void _identityTests() {
  test('of a different server, one without an id and the bound one, only the '
      'last is verified; the one without an id is asked again', () async {
    final db = testDatabase();
    final repository = ServerBindingRepository(db);
    final row = await repository.ensureBinding(
      'http://a',
      userId: testUserId,
      instanceId: 'A',
    );
    final retries = <void Function()>[];
    final control = ControlledGate(
      db,
      timer: (_, fire) {
        retries.add(fire);
        return Timer(Duration.zero, () {});
      },
    );
    addTearDown(control.dispose);
    final gate = control.gate;

    Future<void> untouched() async {
      final now = (await repository.current())!;
      expect(now.localBindingId, row.localBindingId);
      expect((now.instanceId, now.userId), ('A', testUserId));
      expect(now.lastBaseUrl, 'http://a');
    }

    await verifyGate(control, url: 'http://b', instanceId: 'B');
    expect(
      gate.state,
      isA<BindingDifferentServer>()
          .having((it) => it.boundInstanceId, 'bound', 'A')
          .having((it) => it.serverInstanceId, 'server', 'B'),
    );
    expect(retries, isEmpty);
    await untouched();

    final silent = gate.startConnection('http://b');
    await control.nextProbe(after: 1, url: 'http://b');
    control.respond(null);
    await silent;
    expect(gate.state, isA<BindingUnverified>());
    expect(gate.isVerifiedNow, isFalse);
    await untouched();

    retries.single();
    await control.nextProbe(after: 2, url: 'http://b');
    control.respond('A');
    expect(await gate.awaitVerified(), row.localBindingId);
    expect((gate.state as BindingVerified).instanceId, 'A');
    expect((await repository.current())!.lastBaseUrl, 'http://b');
  });
}
