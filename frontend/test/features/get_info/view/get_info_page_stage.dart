import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/get_info/get_info.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/ui/common/value_line.dart';

import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../fake_get_info_commands.dart';

export '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;

/// 'Night Drive', as the approved pages have it.
final shownTrack = TrackScope(sampleLibrary.playing);

GetInfoPage infoPage() => GetInfoPage(track: shownTrack);

/// Of the file on the server, which is not on the device.
const streamedFacts = GetInfoFacts(
  codec: 'FLAC',
  bitrateKbps: 960,
  sampleRateHz: 44100,
  bitDepth: 16,
  length: Duration(minutes: 4, seconds: 12),
  channels: 2,
  serverBytes: 30240000,
  isOnDevice: false,
  deviceBytes: null,
  deviceQuality: null,
  path: '—',
);

/// As [streamedFacts], with a download.
const downloadedFacts = GetInfoFacts(
  codec: 'FLAC',
  bitrateKbps: 960,
  sampleRateHz: 44100,
  bitDepth: 16,
  length: Duration(minutes: 4, seconds: 12),
  channels: 2,
  serverBytes: 30240000,
  isOnDevice: true,
  deviceBytes: 6048000,
  deviceQuality: '192 kbps',
  path: '/music/Night Drive.m4a',
);

const unknownFacts = GetInfoFacts(
  codec: null,
  bitrateKbps: null,
  sampleRateHz: null,
  bitDepth: null,
  length: null,
  channels: null,
  serverBytes: null,
  isOnDevice: false,
  deviceBytes: null,
  deviceQuality: null,
  path: '—',
);

const nightDriveTags = <String, Object?>{
  'title': 'Night Drive',
  'artist': 'Mira Velde',
  'album': 'Salt and Signal',
  'album_artist': 'Mira Velde',
  'year': 2019,
  'date': '2019-03-08',
  'genre': 'Electronic',
  'track_number': 2,
  'disc_number': 1,
};

/// A page that shows [facts] and [stored], and is edited where [edit] is given.
GetInfoState infoState({
  LoadStatus status = const ReadyStatus(),
  GetInfoFacts facts = streamedFacts,
  List<FieldDescriptor> tags = defaultEditableTrackFields,
  Map<String, Object?> stored = nightDriveTags,
  Map<String, Object?>? edit,
  TagSuggestions? suggestions,
  bool isSaving = false,
  bool writesFile = false,
  bool offersConvert = true,
}) {
  var changes = const MetadataEdit.empty();
  edit?.forEach((key, value) => changes = changes.set(key, value));
  return GetInfoState(
    status: status,
    tabName: 'Library',
    title: trackTitleOrUnknown(stored['title'] as String?),
    facts: facts,
    tags: tags,
    stored: stored,
    edit: changes,
    suggestions: suggestions,
    isEditing: edit != null,
    isSaving: isSaving,
    hasUnsavedChanges: changes.isNotEmpty,
    writesFile: writesFile,
    offersEdit: tags.isNotEmpty,
    offersConvert: offersConvert,
  );
}

/// The page while the track is read: nothing is offered yet.
final loadingInfo = infoState(
  status: const LoadingStatus(),
  tags: const [],
  offersConvert: false,
);

final goneInfo = infoState(
  status: const EmptyStatus(
    message: 'This track is no longer in your library.',
  ),
  tags: const [],
  offersConvert: false,
);

/// Gives the page [state] and has its commands recorded in [commands].
List<Override> infoFakes(GetInfoState state, {GetInfoCommands? commands}) => [
  getInfoStateProvider(shownTrack).overrideWithBuild((_, _) => state),
  getInfoCommandsProvider(
    shownTrack,
  ).overrideWithValue(commands ?? FakeGetInfoCommands()),
];

/// Shows the page alone in [state], in a window as high as all of it needs, and
/// returns what records its commands.
Future<FakeGetInfoCommands> showInfo(
  WidgetTester tester,
  GetInfoState state, {
  double width = 390,
  Widget? home,
}) async {
  final commands = FakeGetInfoCommands();
  await pumpApp(
    tester,
    home ?? infoPage(),
    surface: Size(width, 2400),
    overrides: infoFakes(state, commands: commands),
    wrap: (page, overrides) => ProviderScope(
      key: UniqueKey(),
      overrides: overrides,
      child: osmlApp(.dark, page),
    ),
  );
  await tester.pump();
  return commands;
}

/// Gives the page on the screen another [state].
Future<void> changeInfo(WidgetTester tester, GetInfoState state) async {
  ProviderScope.containerOf(
    tester.element(find.byType(GetInfoPage)),
  ).read(getInfoStateProvider(shownTrack).notifier).state = state;
  await tester.pump();
}

/// The rows of facts on the page, from the top.
List<(String, String)> factsOn(WidgetTester tester) => [
  for (final line in tester.widgetList<ValueLine>(find.byType(ValueLine)))
    (line.label, line.value),
];
