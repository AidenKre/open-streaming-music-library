import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/list_query.dart';

/// What a tap on a row of the Library is for.
sealed class LibraryMode extends ValueEqual {
  const LibraryMode();

  /// What the lists keep, where [isDownloadedOnly] is whether the Downloaded
  /// filter is on.
  LibraryFilter filterWith({required bool isDownloadedOnly}) =>
      LibraryFilter.ofDownloadedOnly(isDownloadedOnly);

  /// Whether a track that is on this device can be picked.
  bool get takesDownloaded => true;

  bool isPickFor(PickPurpose purpose) => false;

  @override
  List<Object?> get fields => const [];
}

/// It opens or plays the row.
final class BrowseMode extends LibraryMode {
  const BrowseMode();
}

/// It picks the row, to play, queue or delete what is picked.
final class SelectMode extends LibraryMode {
  const SelectMode();
}

/// It picks the row for [purpose]. The page then has the filter of this pick
/// in place of Downloaded.
final class PickMode extends LibraryMode {
  const PickMode(this.purpose, {this.isFilterOn = false});

  final PickPurpose purpose;
  final bool isFilterOn;

  /// What the page is called.
  String get title => switch (purpose) {
    PickPurpose.download => 'Download',
    PickPurpose.convert => 'Convert',
  };

  /// What the filter is called.
  String get filterLabel => switch (purpose) {
    PickPurpose.download => 'Not on device',
    PickPurpose.convert => 'FLAC only',
  };

  @override
  LibraryFilter filterWith({required bool isDownloadedOnly}) =>
      switch (purpose) {
        _ when !isFilterOn => LibraryFilter.all,
        PickPurpose.download => LibraryFilter.notOnDevice,
        PickPurpose.convert => LibraryFilter.flacOnly,
      };

  @override
  bool get takesDownloaded => switch (purpose) {
    PickPurpose.download => false,
    PickPurpose.convert => true,
  };

  @override
  bool isPickFor(PickPurpose purpose) => purpose == this.purpose;

  /// The same pick with its filter on when it was off, or the other way round.
  PickMode withFilterSwitched() => PickMode(purpose, isFilterOn: !isFilterOn);

  @override
  List<Object?> get fields => [purpose, isFilterOn];
}
