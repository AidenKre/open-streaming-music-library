import 'package:frontend/models/app/value_equal.dart';

/// The storage-limit card. A line that is null is left out.
class UploadStorageState extends ValueEqual {
  const UploadStorageState({
    required this.libraryText,
    required this.usedFraction,
    required this.batchText,
    required this.roomLeftText,
  });

  /// "At least 40.00 GB of 50.00 GB": the library and what waits on the server,
  /// out of the limit, if there is one. Null while unknown.
  final String? libraryText;

  /// How much of the limit [libraryText] takes, from 0 to 1. Null without a
  /// limit and while unknown.
  final double? usedFraction;

  /// What is announced to the server and not sent yet. Null when that is
  /// nothing, without a limit, and while unknown.
  final String? batchText;

  /// "10.00 GB", or "At most 10.00 GB" while some track sizes are unknown. Null
  /// without a limit and while unknown.
  final String? roomLeftText;

  @override
  List<Object?> get fields => [
    libraryText,
    usedFraction,
    batchText,
    roomLeftText,
  ];
}
