import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  for (final used in [true, false]) {
    test(
      'a fetched cover stays only while a download uses it: $used',
      () async {
        final folder = await Directory.systemTemp.createTemp('cover_if_used_');
        addTearDown(() => folder.delete(recursive: true));
        final store = await LocalCoverArtStore.create(
          apiClient: testApiClient(
            'http://test:8080',
            MockClient((_) async => http.Response.bytes([1], 200)),
          ),
          directoryProvider: () async => folder,
        );
        final asked = <int>[];

        await store.downloadIfUsed(9, (id) async {
          asked.add(id);
          expect(store.has(id), isTrue, reason: 'asked after the fetch');
          return used;
        });

        expect(asked, [9]);
        expect(store.has(9), used);
      },
    );
  }
}
