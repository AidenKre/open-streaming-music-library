// A pass reads each batch it sends whole and in the order of the list, so a
// file cancelled while the pass reads is still part of its batch.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/feature_providers.dart';

import '../../helpers/query_probes.dart';
import '../../helpers/server_binding.dart' show verifyGate;
import '../../helpers/upload_manager_harness.dart';

void main() {
  _cancelBetweenReadsTests();
}

/// The item ids of one allocation body, in its order.
List<String> _itemsOf(String body) => [
  for (final item
      in (jsonDecode(body) as Map<String, dynamic>)['items'] as List<dynamic>)
    (item as Map<String, dynamic>)['item_uuid'] as String,
];

void _cancelBetweenReadsTests() {
  group('a file cancelled between the reads of a pass', () {
    // The count of unsent files is read after the cancelled files and before
    // the waiting ones.
    final reads = GatedSelects(
      where: (sql) => sql.contains('COUNT') && sql.contains('upload_intents'),
    );
    late UploadHarness h;

    setUp(() async {
      h = await UploadHarness.create(interceptor: reads);
      h.feature = const AdvertisedFeature(
        UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
        fromCache: false,
      );
    });
    tearDown(() {
      reads.release();
      return h.dispose();
    });

    test('is the only one of 50 not sent: every batch is allocated whole, in '
        'the order of the list', () async {
      // The ids are u-1 for the first batch, u-2 to u-51 for its files, then
      // u-52 to u-54 for the second batch and its two files.
      await h.manager.addFiles([
        for (var i = 0; i < 50; i++) await h.file('f$i.flac', 'x' * (i + 1)),
      ]);
      h.clock.advance(const Duration(seconds: 1));
      await h.manager.addFiles([
        await h.file('g.flac', 'g'),
        await h.file('h.flac', 'hh'),
      ]);
      await h.manager.cancel('u-53');

      reads.armAt(reads.selects + 1);
      final verified = verifyGate(
        h.gate,
        url: 'http://test',
        instanceId: h.instanceId,
      );
      await reads.reached;
      await h.manager.cancel('u-30');
      reads.release();
      await verified;
      await h.settlePass();
      await h.api.putEntered(itemUuid: 'u-2');

      expect(h.api.allocations.map(_itemsOf), [
        [for (var i = 2; i <= 51; i++) 'u-$i'],
        ['u-53', 'u-54'],
      ]);
      expect(await h.states(), {
        'u-2': 'transferring',
        for (var i = 3; i <= 51; i++) 'u-$i': 'allocated',
        'u-30': 'cancelled',
        'u-53': 'cancelled',
        'u-54': 'allocated',
      });
    });
  });
}
