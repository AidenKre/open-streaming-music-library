// What the review of a deletion says of the tracks it is about, by their
// number. The words that depend on the model's own types are in
// `services/deletion/deletion_text.dart`.
import 'package:frontend/models/count_text.dart';

/// The name of the review.
const deletionReviewName = 'Review deletion';

String deletionHeadline(int count) =>
    'Delete ${countText(count, '1 track', 'tracks')} from the server '
    'permanently';

/// What happens on the server and on the devices.
String removesFromServerText(int count) => count == 1
    ? 'This removes this track from the server. Each device removes its '
          'download of this track when it next syncs.'
    : 'This removes these tracks from the server. Each device removes its '
          'downloads of these tracks when it next syncs.';

const notDeleteDownloadText =
    'This is not Delete download, which only removes the copy on this device.';

/// What is loaded already plays on.
String streamsStopText(int count) => count == 1
    ? 'If this track is playing from the server on any device, it may stop '
          'before its end.'
    : 'Any of these tracks that is playing from the server may stop before '
          'its end, on every device.';

const cannotBeUndoneText = "This can't be undone.";

/// The label of the field for the number of tracks.
String typeToConfirmText(int count) => 'Type $count to confirm';

/// Another number than [count] was typed.
String wrongNumberText(int count) =>
    'This review has ${countText(count, '1 track', 'tracks')}.';

String checkingTracksText(int count) => count == 1
    ? 'Checking the track with the server'
    : 'Checking the tracks with the server';

/// The deletion was handed over; the server has not answered yet.
String deletingTracksText(int count) =>
    'Deleting ${countText(count, '1 track', 'tracks')} from the server.';

/// The copy that must remain is gone, changed, or may be deleted itself.
const pairChangedText =
    'This pair changed while you were reviewing it. Nothing was deleted.';

/// This device could not look up the copy that must remain.
const otherCopyNotReadText =
    "Couldn't check the other copy in the library on this device. Nothing was "
    'deleted.';

/// The file of the copy that must remain is missing on the server or cannot be
/// read there.
const otherCopyNoFileText =
    "The server can't find or read the file of the other copy. Nothing was "
    'deleted.';
