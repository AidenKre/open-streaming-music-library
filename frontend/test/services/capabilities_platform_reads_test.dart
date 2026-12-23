import 'package:flutter_test/flutter_test.dart';

import '../helpers/lib_sources.dart';

const _service = 'services/capabilities.dart';

final _read = RegExp(
  r'\bdefaultTargetPlatform\b|\bTargetPlatform\b|\bkIsWeb\b|\bkIsWasm\b|'
  r'\bPlatform\.(is\w+|operatingSystem\w*)|'
  r'(?<!\bSystemChannels)\.platform\b|\baccessibilityFeatures\b',
);

List<String> _offenders(Map<String, String> sources) => [
  for (final MapEntry(key: path, value: source) in sources.entries)
    if (path != _service && _read.hasMatch(sourceWithoutLineComments(source)))
      path,
];

void main() {
  test('only the service reads the platform', () {
    // The service reads it once, to pass it on.
    final service = sourceWithoutLineComments(libSources()[_service]!);
    expect(RegExp(r'\bdefaultTargetPlatform\b').allMatches(service).length, 1);
    expect(RegExp(r'\bkIsWeb\b').allMatches(service).length, 1);
    // A read anywhere else would be found.
    expect(
      _offenders({
        _service: 'final web = kIsWeb;',
        'main.dart': 'final p = defaultTargetPlatform;',
        'services/a.dart': 'final web = kIsWeb;',
        'services/b.dart': '// kIsWeb in a comment',
        'services/c.dart': 'final mac = Platform.isMacOS;',
        'services/d.dart': 'const c = Capabilities(platform: x);',
        'services/e.dart': 'final mac = p == TargetPlatform.macOS;',
        'ui/f.dart': 'final p = Theme.of(context).platform;',
        'ui/g.dart': 'final p = theme.platform;',
        'ui/h.dart': 'SystemChannels.platform.invokeMethod(m);',
        'ui/i.dart': 'final a = binding.accessibilityFeatures;',
      }),
      [
        'main.dart',
        'services/a.dart',
        'services/c.dart',
        'services/e.dart',
        'ui/f.dart',
        'ui/g.dart',
        'ui/i.dart',
      ],
    );
    expect(_offenders(libSources()), isEmpty);
  });
}
