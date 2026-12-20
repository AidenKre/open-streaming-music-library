import 'package:flutter_test/flutter_test.dart';

import '../../helpers/lib_sources.dart';

/// What [source], at [path] under lib/, imports or exports: lib-relative for
/// this app's files, the URI as written otherwise.
Iterable<String> _targets(String path, String source) sync* {
  final directive = RegExp(
    r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''',
    multiLine: true,
  );
  for (final match in directive.allMatches(source)) {
    final uri = Uri.parse(match.group(1)!);
    if (uri.scheme == 'package' && uri.pathSegments.first == 'frontend') {
      yield uri.pathSegments.skip(1).join('/');
    } else if (uri.scheme.isEmpty) {
      yield Uri.parse(path).resolveUri(uri).path;
    } else {
      yield '$uri';
    }
  }
}

void main() {
  final files = {
    for (final entry in libSources().entries)
      if (entry.key.startsWith('models/app/')) entry.key: entry.value,
  };

  test('models/app/ imports nothing from features/ or ui/, only models/', () {
    expect(files, isNotEmpty);
    final offenders = [
      for (final file in files.entries)
        for (final target in _targets(file.key, file.value))
          if (!target.contains(':') && !target.startsWith('models/'))
            '${file.key}: $target',
    ];
    expect(offenders, isEmpty);
  });

  test('models/app/ is headless', () {
    expect(files, isNotEmpty);
    final banned = RegExp(
      r'^package:(flutter/(widgets|material|cupertino|rendering)\.dart'
      '|flutter_riverpod/)',
    );
    final offenders = [
      for (final file in files.entries)
        for (final target in _targets(file.key, file.value))
          if (banned.hasMatch(target)) '${file.key}: $target',
    ];
    expect(offenders, isEmpty);
  });
}
