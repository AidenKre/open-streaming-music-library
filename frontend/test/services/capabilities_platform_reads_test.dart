import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _service = 'lib/services/capabilities.dart';

// Files that read the platform from before the service existed. Do not add
// to this list: ask the service.
const _olderReaders = {
  'lib/main.dart',
  'lib/playback/codec_support.dart',
  'lib/services/app_files_directory.dart',
  'lib/services/app_lifecycle_service.dart',
  'lib/services/credential_store.dart',
  'lib/services/recap_export_platform.dart',
  'lib/services/uploads/upload_manager.dart',
  'lib/ui/uploads/uploads_controller.dart',
  'lib/ui/widgets/library_card.dart',
};

final _read = RegExp(
  r'\bdefaultTargetPlatform\b|\bkIsWeb\b|\bkIsWasm\b|'
  r'\bPlatform\.(is\w+|operatingSystem\w*)|\)\.platform\b',
);

List<String> _readsIn(File file) => [
  for (final line in file.readAsLinesSync())
    if (!line.trimLeft().startsWith('//'))
      for (final match in _read.allMatches(line)) match.group(0)!,
];

void main() {
  test('the service reads the platform once, to pass it on', () {
    expect(_readsIn(File(_service)), ['defaultTargetPlatform']);
  });

  test('no other new file under lib/ reads the platform', () {
    final offenders = <String>[];
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final path = p.posix.joinAll(p.split(file.path));
      if (path == _service || _olderReaders.contains(path)) continue;
      if (_readsIn(file).isNotEmpty) offenders.add(path);
    }
    expect(offenders, isEmpty);
  });
}
