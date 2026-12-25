import 'dart:io';

import 'lib_sources.dart';

/// The Swift code of the runner of [system], `ios` or `macos`.
String readRunnerSwift(String system) => [
  for (final file in Directory('$system/Runner').listSync().whereType<File>())
    if (file.path.endsWith('.swift')) file.readAsStringSync(),
].join('\n');

/// The methods that [swift] answers on each channel it makes, by the name of
/// the channel. Comments do not count.
Map<String, Set<String>> swiftChannels(String swift) {
  final code = sourceWithoutLineComments(swift);
  final made = [
    ...RegExp(r'FlutterMethodChannel\(\s*name:\s*"([^"]+)"').allMatches(code),
  ];
  return {
    for (final (index, channel) in made.indexed)
      channel.group(1)!: _methodsIn(
        code.substring(channel.end, made.elementAtOrNull(index + 1)?.start),
      ),
  };
}

/// The texts that [handler] compares `call.method` with, or has a `case` for.
Set<String> _methodsIn(String handler) => {
  for (final test in RegExp(
    r'call\.method == "[^"]+"|\bcase "[^:]+:',
  ).allMatches(handler))
    for (final text in RegExp('"([^"]+)"').allMatches(test.group(0)!))
      text.group(1)!,
};
