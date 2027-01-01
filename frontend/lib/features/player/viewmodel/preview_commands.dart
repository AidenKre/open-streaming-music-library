import 'package:frontend/models/audio_preview.dart';

/// Listening to one file beside the library's music, which pauses for it.
/// There is one preview at a time: another one takes its place.
abstract interface class PreviewCommands {
  /// Plays an uploaded file that is not in the library yet, from its start.
  void playStaged(String itemUuid);

  /// Plays a track of the library, from its start.
  void playLibraryTrack(String trackUuid);

  void pause();

  /// Goes on after a pause. A preview that ended, could not play or was stopped
  /// by the music starts over.
  void resume();

  /// Goes to [position], at most to the end. A preview that ended plays on from
  /// there. Does nothing until the file is loaded.
  void seek(Duration position);

  /// Ends the preview. The music stays paused if the preview was heard.
  void close();

  /// As [close], unless what is previewed is not one that [isOwn]: a page that
  /// is not drawn must not end the preview of another one.
  void closeOwn(bool Function(PreviewSource source) isOwn);
}

/// Plays [source], or pauses it or goes on with it when it is what [preview]
/// has.
void togglePreview(
  PreviewCommands commands,
  PreviewState preview,
  PreviewSource source,
) {
  if (preview.source != source) {
    switch (source) {
      case StagedUploadPreview(:final itemUuid):
        commands.playStaged(itemUuid);
      case LibraryTrackPreview(:final trackUuid):
        commands.playLibraryTrack(trackUuid);
    }
  } else if (previewIsActive(preview.status)) {
    commands.pause();
  } else {
    commands.resume();
  }
}
