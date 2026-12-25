import 'dart:async';

import 'package:frontend/models/count_text.dart';
import 'package:frontend/services/activity/track_toast.dart';
import 'package:riverpod/riverpod.dart';

/// Tells the person, in one toast, that edits meant for the files of these
/// tracks are saved in the library only. The files of `stillToWrite` of them,
/// it is not known which, are written later and do not count.
final unchangedFilesToastProvider =
    Provider<void Function(Set<String> trackUuids, {int stillToWrite})>(
      (ref) => (trackUuids, {stillToWrite = 0}) {
        final count = trackUuids.length - stillToWrite;
        if (count <= 0) return;
        unawaited(
          showTrackToast(
            ref,
            trackUuids.length == 1 ? trackUuids.single : null,
            (name) => _text(count, name ?? 'a track'),
          ),
        );
      },
    );

/// [track] is what a single one is called.
String _text(int count, String track) => count == 1
    ? 'The file of $track was not changed. The edit is saved in the library '
          'only.'
    : 'The files of ${formatCount(count)} tracks were not changed. The edits '
          'are saved in the library only.';
