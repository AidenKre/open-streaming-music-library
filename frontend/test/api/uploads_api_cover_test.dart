// The picture inside a file that waits for review.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/server_binding.dart';
import '../helpers/stamped_server.dart';
import '../helpers/test_database.dart';

void main() {
  _coverTests();
}

const _picture = [0xff, 0xd8, 7];

/// The uploads API of the server this device is bound to, which answers
/// [status] with the picture. Each path that is asked for is added to [asked].
Future<UploadsApi> _api(List<String> asked, {int status = 200}) async {
  final db = testDatabase();
  await seedTestBinding(db, baseUrl: 'http://s', instanceId: boundInstance);
  final controlled = ControlledGate(db);
  addTearDown(controlled.dispose);
  await verifyGate(controlled, url: 'http://s', instanceId: boundInstance);
  final server = MockClient((request) async {
    asked.add('${request.method} ${request.url.path}');
    return http.Response.bytes(
      _picture,
      status,
      headers: {'x-server-instance-id': boundInstance},
    );
  });
  return UploadsApi(
    api: testApiClient(
      'http://s',
      server,
    ).withInstanceCheck(ServerBindingRepository(db).checkServedBy),
    gate: controlled.gate,
  );
}

void _coverTests() {
  test(
    'the picture of a file comes as bytes from the route of its item',
    () async {
      final asked = <String>[];
      final api = await _api(asked);
      expect(await api.itemCover('u1'), _picture);
      expect(asked, ['GET /tracks/uploads/items/u1/cover']);
    },
  );

  test('it is asked for once, also when the server is busy', () async {
    final asked = <String>[];
    final api = await _api(asked, status: 503);
    await expectLater(api.itemCover('u1'), throwsA(isA<ApiException>()));
    expect(asked, hasLength(1));
  });
}
