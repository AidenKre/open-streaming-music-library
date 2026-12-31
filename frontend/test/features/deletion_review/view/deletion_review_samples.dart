import 'package:frontend/features/deletion_review/deletion_review_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';

const _ready = 'Ready to delete.';

ReviewedTrack reviewedTrack(
  String id,
  String title, {
  Duration? length,
  List<String> details = const [],
  int? bytes,
  String? verdict = _ready,
  bool isBlocking = false,
  bool offersRefresh = false,
}) => ReviewedTrack(
  id: id,
  title: title,
  length: length,
  details: details,
  bytes: bytes,
  verdict: verdict,
  isBlocking: isBlocking,
  offersRefresh: offersRefresh,
);

DeletionReviewState reviewState({
  bool isOpen = true,
  LoadStatus status = const ReadyStatus(),
  int? count,
  required List<ReviewedTrack> tracks,
  String? problem,
  bool? asksForNumber,
  String typedNumber = '',
  bool isNumberWrong = false,
  bool? canDelete,
  bool isSending = false,
}) {
  final number = count ?? tracks.length;
  final asks =
      asksForNumber ?? (status is ReadyStatus && number > 1 && problem == null);
  return DeletionReviewState(
    isOpen: isOpen,
    status: status,
    count: number,
    tracks: tracks,
    problem: problem,
    asksForNumber: asks,
    typedNumber: typedNumber,
    isNumberWrong: isNumberWrong,
    canDelete:
        canDelete ??
        (status is ReadyStatus &&
            problem == null &&
            !isSending &&
            (!asks || typedNumber == '$number')),
    isSending: isSending,
  );
}

/// The tracks of the approved picture, with the sizes of their files.
final approvedTracks = [
  for (final (index, track) in sampleLibrary.deleting.indexed)
    reviewedTrack(
      track.uuidId,
      track.title!,
      length: Duration(seconds: track.duration!.round()),
      bytes: const [24100000, 19700000, 32400000][index],
    ),
];

final _one = approvedTracks.first;

/// A review in each state, by name.
final reviewSamples = <String, DeletionReviewState>{
  'several': reviewState(tracks: approvedTracks),
  'several_wrong': reviewState(
    tracks: approvedTracks,
    typedNumber: '4',
    isNumberWrong: true,
  ),
  'several_right': reviewState(tracks: approvedTracks, typedNumber: '3'),
  'one': reviewState(tracks: [_one]),
  'loading': reviewState(status: const LoadingStatus(), count: 3, tracks: []),
  'conflict': reviewState(
    tracks: [
      _one,
      reviewedTrack(
        approvedTracks[1].id,
        approvedTracks[1].title,
        length: approvedTracks[1].length,
        bytes: approvedTracks[1].bytes,
        verdict:
            'This track changed since you selected it. Refresh it or remove it '
            'from the selection.',
        isBlocking: true,
        offersRefresh: true,
      ),
    ],
    problem:
        "Some tracks can't be deleted as they are: refresh or remove them "
        'first.',
  ),
  'missing_file': reviewState(
    tracks: [
      reviewedTrack(
        _one.id,
        _one.title,
        length: _one.length,
        verdict:
            'Remove missing-file catalog entry: the file is already gone from '
            'the server, so only the catalog entry will be deleted.',
      ),
    ],
  ),
  'pair_changed': reviewState(
    tracks: [
      reviewedTrack(
        _one.id,
        _one.title,
        length: _one.length,
        details: const ['MP3, 320 kbps', 'Quiet Rooms (Deluxe)'],
        bytes: 8000000,
      ),
    ],
    problem:
        'This pair changed while you were reviewing it. Nothing was deleted.',
  ),
  'too_many': reviewState(
    status: const ErrorStatus(
      message:
          'You can delete up to 100 tracks at a time. Select fewer and delete '
          'them in batches.',
      canRetry: false,
    ),
    count: 112,
    tracks: [],
  ),
  'blocked': reviewState(
    tracks: approvedTracks,
    asksForNumber: true,
    typedNumber: '3',
    canDelete: false,
    problem:
        'An earlier deletion of some of these tracks is still waiting for the '
        "server's answer. They can't be sent again until it's known.",
  ),
  'error': reviewState(
    status: const ErrorStatus(
      message: "Couldn't reach the server. Nothing was deleted.",
      canRetry: true,
    ),
    count: 3,
    tracks: [],
  ),
  'sending': reviewState(
    tracks: approvedTracks,
    typedNumber: '3',
    isSending: true,
  ),
};
