import 'package:flutter_test/flutter_test.dart';

import '../helpers/lib_sources.dart';

const _service = 'services/capabilities.dart';
const _newCode = ['features/', 'ui/design/', 'ui/common/', 'ui/shell/'];

final _read = RegExp(
  r'\bdefaultTargetPlatform\b|\bkIsWeb\b|\bkIsWasm\b|'
  r'\bPlatform\.(is\w+|operatingSystem\w*)|\)\.platform\b',
);

List<String> _readsIn(String source) => [
  for (final match in _read.allMatches(sourceWithoutLineComments(source)))
    match.group(0)!,
];

List<String> _offenders(Map<String, String> sources) => [
  for (final MapEntry(key: path, value: source) in sources.entries)
    if (_newCode.any(path.startsWith) && _readsIn(source).isNotEmpty) path,
];

void main() {
  test('the service reads the platform once, to pass it on', () {
    expect(_readsIn(libSources()[_service]!), ['defaultTargetPlatform']);
  });

  test('a platform read in new code is found', () {
    expect(
      _offenders({
        'features/a/view/a.dart': 'final web = kIsWeb;',
        'ui/design/b.dart': '// kIsWeb in a comment',
        'ui/common/c.dart': 'final mac = Platform.isMacOS;',
        'ui/shell/d.dart': 'final p = Theme.of(context).platform;',
        'services/e.dart': 'final web = kIsWeb;',
      }),
      ['features/a/view/a.dart', 'ui/common/c.dart', 'ui/shell/d.dart'],
    );
  });

  test('no new code reads the platform', () {
    expect(_offenders(libSources()), isEmpty);
  });
}
