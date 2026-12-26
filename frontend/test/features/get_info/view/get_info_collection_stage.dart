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
import 'package:frontend/models/ui/collection_facts.dart';

import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../fake_get_info_commands.dart';

const salt = AlbumScope(artistId: 1, albumId: 1);
const mira = ArtistScope(artistId: 1);

/// A noon in UTC, so that every time zone has the same day.
final addedInMarch =
    DateTime.utc(2025, 3, 14, 12).millisecondsSinceEpoch ~/ 1000;

/// Of 'Salt and Signal', as the approved pages have it.
AlbumInfoFacts albumFacts({
  int trackCount = 11,
  Duration? length = const Duration(minutes: 40, seconds: 37),
  int? serverBytes = 292000000,
  int downloadedCount = 4,
  String? format = 'FLAC · 16 bit · 44.1 kHz (all 11)',
  int? discCount = 1,
  String? downloadedQuality = '192 kbps',
}) => AlbumInfoFacts(
  trackCount: trackCount,
  length: length,
  serverBytes: serverBytes,
  downloadedCount: downloadedCount,
  addedAt: addedInMarch,
  format: format,
  discCount: discCount,
  downloadedQuality: downloadedQuality,
);

/// Of Mira Velde, as the approved pages have them.
ArtistInfoFacts artistFacts({
  Duration? length = const Duration(hours: 3, minutes: 21),
  int? serverBytes = 1500000000,
}) => ArtistInfoFacts(
  trackCount: 56,
  length: length,
  serverBytes: serverBytes,
  downloadedCount: 16,
  addedAt: addedInMarch,
  albumCount: 5,
  singleCount: 7,
);

/// The albums with the artist's name, and the singles.
NamePlaces namePlaces({int albums = 5, int singles = 7}) => NamePlaces(
  albums: [
    for (final (index, (title, year, count, cover)) in const [
      ('Salt and Signal', 2019, 11, 0),
      ('Paper Hearts', 2020, 9, 1),
      ('Quiet Hours', 2022, 10, 2),
      ('Night Glass', 2024, 8, 3),
      ('White Room', 2025, 11, 22),
    ].take(albums).indexed)
      NamedAlbum(
        albumId: index + 1,
        title: title,
        year: year,
        coverArtId: cover,
        trackCount: count,
      ),
  ],
  singleCount: singles,
);

const albumValues = <String, Object?>{
  'album': 'Salt and Signal',
  'album_artist': 'Mira Velde',
  'genre': 'Electronic',
  'year': 2019,
  'date': '2019-03-08',
};

const multipleGenres = {
  'genre': 'Tracks have multiple genres: Electronic, Ambient, Folk',
};

/// The tags of [defaultEditableTrackFields] that an album has.
final albumTags = [
  for (final field in defaultEditableTrackFields)
    if (albumValues.containsKey(field.key)) field,
];

const nameTag = FieldDescriptor(
  key: 'artist',
  label: 'Name',
  valueType: 'text',
  editable: true,
);

/// A page of an album that shows [stored], and is edited where [edit] is
/// given.
GetInfoCollectionState albumState({
  LoadStatus status = const ReadyStatus(),
  String? title = 'Salt and Signal',
  String? artist = 'Mira Velde',
  AlbumInfoFacts? facts,
  Map<String, Object?>? stored,
  Map<String, String> mixed = const {},
  List<FieldDescriptor>? tags,
  Map<String, Object?>? edit,
  int editedCount = 11,
  int fileCount = 11,
  bool isSaving = false,
  bool writesFile = false,
  bool offersConvert = true,
  bool isServerSaving = false,
  double? serverProgress,
}) => _state(
  status: status,
  title: title,
  artist: artist,
  facts: facts ?? albumFacts(),
  tags: tags ?? albumTags,
  stored: stored ?? {...albumValues}
    ..removeWhere((k, _) => mixed.containsKey(k)),
  mixed: mixed,
  edit: edit,
  editedCount: editedCount,
  fileCount: fileCount,
  reach: 'Applies to all 11 tracks',
  places: null,
  isSaving: isSaving,
  writesFile: writesFile,
  offersConvert: offersConvert,
  isServerSaving: isServerSaving,
  serverProgress: serverProgress,
);

/// As [albumState], for an artist.
GetInfoCollectionState artistState({
  ArtistInfoFacts? facts,
  NamePlaces? places,
  Map<String, Object?>? edit,
  bool isSaving = false,
  bool offersConvert = true,
  bool isServerSaving = false,
  double? serverProgress,
}) => _state(
  status: const ReadyStatus(),
  title: 'Mira Velde',
  artist: null,
  facts: facts ?? artistFacts(),
  tags: const [nameTag],
  stored: const {'artist': 'Mira Velde'},
  mixed: const {},
  edit: edit,
  editedCount: 56,
  fileCount: 56,
  reach: 'Renames the artist on 56 tracks',
  places: places ?? namePlaces(),
  isSaving: isSaving,
  writesFile: false,
  offersConvert: offersConvert,
  isServerSaving: isServerSaving,
  serverProgress: serverProgress,
);

GetInfoCollectionState _state({
  required LoadStatus status,
  required String? title,
  required String? artist,
  required CollectionFacts facts,
  required List<FieldDescriptor> tags,
  required Map<String, Object?> stored,
  required Map<String, String> mixed,
  required Map<String, Object?>? edit,
  required int editedCount,
  required int fileCount,
  required String reach,
  required NamePlaces? places,
  required bool isSaving,
  required bool writesFile,
  required bool offersConvert,
  required bool isServerSaving,
  required double? serverProgress,
}) {
  var changes = const MetadataEdit.empty();
  edit?.forEach((key, value) => changes = changes.set(key, value));
  final isRead = status == const ReadyStatus();
  return GetInfoCollectionState(
    status: status,
    tabName: 'Library',
    title: isRead ? title : null,
    artist: isRead ? artist : null,
    editedCount: isRead ? editedCount : 0,
    fileCount: isRead ? fileCount : 0,
    facts: isRead ? facts : null,
    tags: isRead ? tags : const [],
    stored: isRead ? stored : const {},
    mixed: isRead ? mixed : const {},
    edit: changes,
    suggestions: null,
    isEditing: edit != null,
    isSaving: isSaving,
    hasUnsavedChanges: changes.isNotEmpty,
    writesFile: writesFile,
    offersEdit: isRead && tags.isNotEmpty,
    offersConvert: isRead && offersConvert,
    reach: isRead ? reach : null,
    namePlaces: isRead ? places : null,
    isServerSaving: isServerSaving,
    serverProgress: serverProgress,
  );
}

/// The scope that [state] is shown for.
CollectionScope scopeOf(GetInfoCollectionState state) =>
    state.namePlaces == null ? salt : mira;

GetInfoCollectionPage collectionPage(CollectionScope scope) =>
    GetInfoCollectionPage(collection: scope);

/// Gives the pages of [salt] and [mira] the [state] and has their commands
/// recorded in [commands].
List<Override> collectionFakes(
  GetInfoCollectionState state, {
  GetInfoCommands? commands,
}) {
  final recorded = commands ?? FakeGetInfoCommands();
  return [
    for (final CollectionScope scope in const [salt, mira]) ...[
      getInfoCollectionStateProvider(scope).overrideWithBuild((_, _) => state),
      getInfoCollectionCommandsProvider(scope).overrideWithValue(recorded),
    ],
  ];
}

/// Shows the page alone in [state], in a window as high as all of it needs, and
/// returns what records its commands.
Future<FakeGetInfoCommands> showCollection(
  WidgetTester tester,
  GetInfoCollectionState state, {
  double width = 390,
}) async {
  final commands = FakeGetInfoCommands();
  await pumpApp(
    tester,
    collectionPage(scopeOf(state)),
    surface: Size(width, 2400),
    overrides: collectionFakes(state, commands: commands),
    wrap: (page, overrides) => ProviderScope(
      key: UniqueKey(),
      overrides: overrides,
      child: osmlApp(.dark, page),
    ),
  );
  await tester.pump();
  return commands;
}
