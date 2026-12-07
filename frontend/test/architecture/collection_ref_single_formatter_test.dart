// `CollectionRef` is the only code that formats
// or parses collection history refs (`<instance_id>:<id>`). Any other file
// that interpolates an instance id before a colon, splits or searches a
// string on ':', or builds a `HistoryIntent` by hand would be a second
// formatter or parser.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/lib_sources.dart';

const _formatter = 'lib/models/collection_ref.dart';
const _intent = 'lib/models/history_intent.dart';

/// `file:line: text` for every line of lib/ (outside [except]) matching
/// [pattern].
List<String> _offenders(RegExp pattern, {required Set<String> except}) => [
      for (final MapEntry(key: key, value: source) in libSources().entries)
        if (!key.endsWith('.g.dart') && !except.contains('lib/$key'))
          for (final (i, line) in const LineSplitter().convert(source).indexed)
            if (pattern.hasMatch(line)) 'lib/$key:${i + 1}: ${line.trim()}',
    ];

/// An instance id (or a bound prefix) interpolated right before a colon:
/// `'$instanceId:'`, `'${binding.instanceId!}:'`, `'${b.instanceId ?? ''}:'`,
/// `'$bound:'`, `'$boundInstanceId:'`.
final _prefixFormat = RegExp(r'\$(\{[^}]*([iI]nstance|[bB]ound)[^}]*\}'
    r'|[A-Za-z_]*([iI]nstance|[bB]ound)[A-Za-z0-9_]*):');

/// A string split or searched on a colon, literal or RegExp.
final _colonParse = RegExp(
    r'''\b(split|indexOf|lastIndexOf|contains)\(\s*(RegExp\(\s*r?)?['"]:['"]''');

/// Any `HistoryIntent(...)` construction: outside the model file only
/// `HistoryIntent.track` and `HistoryIntent.forScope` build intents.
final _intentCtor = RegExp(r'\bHistoryIntent\(');

void main() {
  test('the guard patterns catch the hand-written forms they target', () {
    for (final line in [
      r"""final ref = '$instanceId:$id';""",
      r"""final ref = '${binding.instanceId!}:$id';""",
      r"""final ref = '${b.instanceId ?? ''}:${scope.albumId}';""",
      r"""if (ref.startsWith('$bound:')) {""",
      r"""final p = '$boundInstanceId:';""",
    ]) {
      expect(_prefixFormat.hasMatch(line), isTrue, reason: line);
    }
    expect(_prefixFormat.hasMatch(r"""return '$minutes:$ss';"""), isFalse);
    for (final line in [
      r"""ref.split(':')""",
      r"""ref.split(RegExp(':'))""",
      r"""ref.split(RegExp(r':'))""",
      r"""ref.indexOf(':')""",
      r"""ref.contains(':')""",
    ]) {
      expect(_colonParse.hasMatch(line), isTrue, reason: line);
    }
    for (final line in [
      r"""HistoryIntent('album', ref)""",
      r"""HistoryIntent(type, ref.format())""",
      r"""const HistoryIntent('artist', 'x')""",
    ]) {
      expect(_intentCtor.hasMatch(line), isTrue, reason: line);
    }
    expect(_intentCtor.hasMatch('HistoryIntent.track(uuid)'), isFalse);
  });

  test('the formatter exists where this guard expects it', () {
    expect(libSources(), contains(_formatter.substring('lib/'.length)));
    final source = libSources()[_formatter.substring('lib/'.length)]!;
    expect(source, contains('final class CollectionRef'));
    expect(source, contains('static CollectionRef? tryParse('));
    expect(source, contains('static CollectionRef? fromScope('));
  });

  test('no other file interpolates an instance id before a colon', () {
    expect(_offenders(_prefixFormat, except: {_formatter}), isEmpty);
  });

  test('no other file splits or searches a string on a colon', () {
    expect(_offenders(_colonParse, except: {_formatter}), isEmpty);
  });

  test('intents are built only in the HistoryIntent model file', () {
    expect(_offenders(_intentCtor, except: {_intent}), isEmpty);
  });
}
