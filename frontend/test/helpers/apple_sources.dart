import 'dart:io';

/// The Swift code of the runner of [system], `ios` or `macos`.
String readRunnerSwift(String system) => [
  for (final file in Directory('$system/Runner').listSync().whereType<File>())
    if (file.path.endsWith('.swift')) file.readAsStringSync(),
].join('\n');

/// The methods that [swift] answers on each channel it makes, by the name of
/// the channel. Comments do not count.
Map<String, Set<String>> swiftChannels(String swift) =>
    throw UnimplementedError();
