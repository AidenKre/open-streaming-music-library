import 'dart:async';

import 'package:frontend/models/count_text.dart';
import 'package:frontend/services/activity/track_toast.dart';
import 'package:riverpod/riverpod.dart';

/// Tells the person, in one toast, that edits meant for the files of these
/// tracks are saved in the library only.
final unchangedFilesToastProvider =
    Provider<void Function(Set<String> trackUuids)>(
      (ref) => (trackUuids) {
        if (trackUuids.isEmpty) return;
        unawaited(
          showTrackToast(
            ref,
            trackUuids.length == 1 ? trackUuids.single : null,
            (name) => _text(trackUuids.length, name ?? 'a track'),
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
