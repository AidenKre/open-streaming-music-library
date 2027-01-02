import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/edit_issue.dart';
import 'package:frontend/models/library_scope.dart';

EditIssuesState issuesState(
  List<EditIssue> issues, {
  bool isOpen = true,
  LoadStatus status = const ReadyStatus(),
  EditQuestion? asked,
  QueuedMerge? merge,
  Set<int> sending = const {},
  String? sendOffReason,
}) => EditIssuesState(
  isOpen: isOpen,
  status: status,
  issues: issues,
  asked: asked,
  merge: merge,
  sending: sending,
  sendOffReason: sendOffReason,
);

/// The track that the approved pages are about.
final trackConflict = EditConflict(
  entryId: 1,
  name: 'Night Drive',
  artist: 'Mira Velde',
  trackCount: null,
  changedCount: 0,
  changedTracks: const [],
);

final albumConflict = EditConflict(
  entryId: 2,
  name: 'Salt and Signal',
  artist: 'Mira Velde',
  trackCount: 11,
  changedCount: 2,
  changedTracks: const ['Night Drive', 'Paper Lanterns'],
);

const mergeQuestion = MergeQuestion(
  entryId: 3,
  name: 'Mira Veld',
  trackCount: 8,
  renamed: ArtistScope(artistId: 7),
  newName: 'Mira Velde',
  question:
      'Another artist is now called Mira Velde. Renaming would merge the two.',
);

final sampleMerge = ArtistMergePreview(
  into: const ArtistScope(artistId: 3),
  intoName: 'Mira Velde',
  changedTracks: 8,
  movedAlbums: 2,
  movedSingles: 1,
  tracksAfterwards: 41,
  renamedAlbums: const [
    RenamedAlbum(
      albumId: 5,
      oldName: 'Salt and Signal',
      newName: 'Salt and Signal (Mira Veld)',
    ),
  ],
);

const rejectedAlbum = RejectedEdit(
  entryId: 4,
  name: 'Tidewater',
  artist: 'Jonas Ekholm',
  trackCount: 9,
  reason: 'The album or one of its tracks is no longer on the server.',
);

const unsavedTrack = UnsavedEdit(
  entryId: 5,
  name: 'Glass Harbour',
  artist: 'Jonas Ekholm',
  trackCount: null,
  sentence: 'The server has not enough space. Nothing was changed.',
);

final _several = <EditIssue>[
  unsavedTrack,
  trackConflict,
  rejectedAlbum,
  albumConflict,
  mergeQuestion,
];

EditIssuesState _merging(QueuedMerge merge) =>
    issuesState(const [mergeQuestion], asked: mergeQuestion, merge: merge);

/// Every state of the sheet, by name.
final issueSamples = <String, EditIssuesState>{
  'conflict': issuesState([trackConflict], asked: trackConflict),
  'album_conflict': issuesState([albumConflict], asked: albumConflict),
  'merge': issuesState(
    const [mergeQuestion],
    asked: mergeQuestion,
    merge: MergeRead(sampleMerge),
  ),
  'merge_loading': _merging(const MergeLoading()),
  'merge_unread': _merging(const MergeUnread()),
  'merge_not_needed': _merging(const MergeNotNeeded()),
  'several': issuesState(_several),
  'rejected': issuesState(const [rejectedAlbum]),
  'unsaved': issuesState(const [unsavedTrack]),
  'sending': issuesState(const [unsavedTrack], sending: const {5}),
  'unsaved_offline': issuesState(const [
    unsavedTrack,
  ], sendOffReason: 'Unavailable while offline'),
  'loading': issuesState(const [], status: const LoadingStatus()),
  'empty': issuesState(
    const [],
    status: const EmptyStatus(message: 'Nothing to review'),
  ),
  'error': issuesState(
    const [],
    status: const ErrorStatus(
      message: "Couldn't load your edits.",
      canRetry: true,
    ),
  ),
};
