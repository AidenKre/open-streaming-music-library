import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

String _infoWithField(String key) => jsonEncode({
  'entities': {
    'track': {
      'fields': [
        {'key': key, 'label': key, 'valueType': 'text', 'editable': true},
      ],
      'actions': <String>[],
    },
  },
});

void main() {
  test('what another server at the address of the own one can do is neither '
      'used nor stored', () async {
    final own = _infoWithField('title');
    SharedPreferences.setMockInitialValues({'appInfo.cache': own});
    final db = testDatabase();
    await seedTestBinding(db);
    var servedBy = 'inst-2';
    var answer = _infoWithField('artist');
    final container = testContainer(
      db: db,
      offline: false,
      api: testApiClient(
        'http://test',
        MockClient(
          (_) async => http.Response(
            answer,
            200,
            headers: {
              'content-type': 'application/json',
              'x-server-instance-id': servedBy,
            },
          ),
        ),
      ),
    );
    final prefs = await SharedPreferences.getInstance();

    final info = await readTestProvider(container, appInfoProvider);
    expect(info.entity('track')!.fields.single.key, 'title');
    expect(info.fromCache, isTrue);
    expect(prefs.getString('appInfo.cache'), own);

    servedBy = testInstanceId;
    answer = _infoWithField('genre');
    container.invalidate(appInfoProvider);
    final live = await readTestProvider(container, appInfoProvider);
    expect(live.entity('track')!.fields.single.key, 'genre');
    expect(live.fromCache, isFalse);
    expect(prefs.getString('appInfo.cache'), answer);
  });
}
