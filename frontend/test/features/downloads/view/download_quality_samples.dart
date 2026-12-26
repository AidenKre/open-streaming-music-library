import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/library_scope.dart';

import '../fake_downloads_commands.dart';

/// The question of the approved pages, for one download while 192 kbps is set.
final approvedOnce = _promptOf(
  const DownloadInQuality(AlbumScope(artistId: 4, albumId: 9)),
  chosen: null,
  marked: '192',
  mark: 'Default',
);

/// The question for the default. The approved page has it for streams, with
/// Original in use.
final approvedDefault = _promptOf(
  const SetDefaultQuality(),
  chosen: 'original',
  marked: 'original',
  mark: 'In use',
);

DownloadQualityPrompt _promptOf(
  QualityPurpose purpose, {
  required String? chosen,
  required String marked,
  required String mark,
}) => DownloadQualityPrompt(
  purpose: purpose,
  chosen: chosen,
  choices: [
    for (final (quality, label, codec, megabytes) in const [
      ('original', 'Original', 'As is', 430),
      ('320', '320 kbps', 'AAC', 144),
      ('256', '256 kbps', 'AAC', 115),
      ('192', '192 kbps', 'AAC', 86),
      ('128', '128 kbps', 'AAC', 58),
    ])
      QualityChoice(
        quality: quality,
        label: label,
        usage: '$codec · about $megabytes MB an hour',
        compactUsage: '$codec · $megabytes MB an hour',
        mark: quality == marked ? mark : null,
      ),
  ],
);

/// Has [prompt] open and its commands recorded in [commands].
List<Override> qualityFakes(
  DownloadQualityPrompt prompt, {
  DownloadQualityCommands? commands,
}) => [
  downloadQualityPromptProvider.overrideWithBuild((_, _) => prompt),
  downloadQualityCommandsProvider.overrideWithValue(
    commands ?? FakeDownloadQualityCommands(),
  ),
];
