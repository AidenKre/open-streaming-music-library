import 'package:flutter_test/flutter_test.dart';

import 'layering_rules.dart';

const _old = 'ui/snapshot_paging_controller.dart';
const _new = 'services/snapshot_paging_controller.dart';

const _importers = [
  'ui/listening_stats/listening_ranking_controller.dart',
  'ui/feed/see_all_recents_controller.dart',
];

void main() {
  final files = appSources.files;

  test('the old paging file is gone and both importers use the model one', () {
    expect(files.keys, isNot(contains(_old)));
    expect([
      for (final file in files.values)
        if (file.targets.contains(_old)) file.path,
    ], isEmpty);
    for (final path in _importers) {
      expect(files[path]!.targets, contains(_new), reason: path);
    }
    expect(
      [
        for (final file in files.values)
          for (final type in file.classes)
            if (type.name == 'SnapshotPagingController') file.path,
      ],
      [_new],
    );
  });

  // That no other file of the model does either is a row of layering_rules.dart.
  test('the paging base imports nothing from ui', () {
    expect(
      files[_new]!.targets.where((target) => target.startsWith('ui/')),
      isEmpty,
    );
  });
}
