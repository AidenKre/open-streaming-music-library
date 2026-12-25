import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/value_equal.dart';

/// A page that works on the whole library, in the order they are listed.
enum LibraryTool {
  conversions('Conversions', OpenConversions()),
  manageLibrary('Manage library', OpenManageLibrary()),
  possibleDuplicates('Possible duplicates', OpenDuplicates()),
  uploads('Uploads', OpenUploads()),
  downloads('Downloads', OpenDownloads()),
  listeningStats('Listening stats', OpenStats());

  const LibraryTool(this.label, this.destination);

  final String label;
  final Destination destination;
}

/// One line of Home's shortcuts.
final class HomeShortcut extends ValueEqual {
  const HomeShortcut({
    required this.label,
    required this.count,
    required this.destination,
  });

  final String label;

  /// Null: not known, or a shortcut that never has a number.
  final int? count;

  final Destination destination;

  @override
  List<Object?> get fields => [label, count, destination];
}
