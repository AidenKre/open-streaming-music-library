import 'dart:developer' as developer;

import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/providers/providers.dart';
import 'package:riverpod/riverpod.dart';

/// Shows what [textFor] says with the name of the track; null: nothing.
Future<void> showTrackToast(
  Ref ref,
  String? trackUuid,
  String? Function(String? name) textFor,
) async {
  final name = trackUuid == null ? null : await _nameOf(ref, trackUuid);
  final text = textFor(name);
  if (text == null || !ref.mounted) return;
  ref.read(effectsCommandsProvider).showToast(ToastMessage(text));
}

/// Null when this device does not know the track, or not its title.
Future<String?> _nameOf(Ref ref, String trackUuid) async {
  try {
    final track = await ref.read(browseRepositoryProvider).getTrack(trackUuid);
    final title = track?.title;
    return title == null || title.trim().isEmpty ? null : title;
  } on Object catch (error) {
    developer.log(
      'no name for a toast: ${error.runtimeType}',
      name: 'TrackToast',
    );
    return null;
  }
}
