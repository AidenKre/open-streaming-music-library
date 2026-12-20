// A view-model file's export hands its target to every view importing it, so
// the view-model rule holds exports tighter than imports.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'layering_rules.dart';

const _publicViewModel = 'features/album/album_viewmodel.dart';

void main() {
  late Directory lib;
  setUp(() => lib = Directory.systemTemp.createTempSync('layering'));
  tearDown(() => lib.deleteSync(recursive: true));

  List<LayeringViolation> violationsOf(List<String> directives) {
    File('${lib.path}/$_publicViewModel')
      ..createSync(recursive: true)
      ..writeAsStringSync('${directives.join('\n')}\n');
    return scanLayering(LayeringRule.viewModels, lib).violations;
  }

  group('view models', () {
    test('catches an export of a layer a view may not import', () {
      expect(
        violationsOf([
          "export 'package:frontend/providers/a.dart';",
          "export 'package:frontend/repositories/b.dart';",
        ]),
        unorderedEquals([
          (file: _publicViewModel, target: 'providers/a.dart'),
          (file: _publicViewModel, target: 'repositories/b.dart'),
        ]),
      );
    });

    test('allows exporting view-model files and models/', () {
      expect(
        violationsOf([
          "export 'viewmodel/album_view_model.dart';",
          "export 'package:frontend/models/app/toast.dart';",
        ]),
        isEmpty,
      );
    });
  });
}
