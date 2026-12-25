import 'package:frontend/models/app/value_equal.dart';

/// A message for the user after an action on the Uploads page.
class UploadsNotice extends ValueEqual {
  UploadsNotice(this.title, [List<String> lines = const []])
    : lines = List.unmodifiable(lines);

  final String title;

  /// One line per file ("name: reason").
  final List<String> lines;

  @override
  List<Object?> get fields => [title, lines];
}

const noUploadsText = 'No uploads yet.';
const uploadsUnreadableText =
    "Couldn't read the list of uploads on this device.";
