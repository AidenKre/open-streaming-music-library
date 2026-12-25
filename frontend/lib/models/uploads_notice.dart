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

/// Under a chip other than All.
const noUploadsInListText = 'No uploads in this list.';
const uploadsUnreadableText =
    "Couldn't read the list of uploads on this device.";
