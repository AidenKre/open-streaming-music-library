import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/playback_availability.dart';

/// What an entry of the item menu does. A view gives each its sign.
enum ItemActionKind {
  play,
  shuffle,
  playNext,
  addToQueue,
  goToAlbum,
  goToArtist,
  download,
  downloadAgain,
  deleteDownload,
  deleteDamagedFile,
  getInfo,
  convert,
  cancelConversion,
  removeFromQueue,
}

/// One entry of the item menu, as plain data.
final class ItemAction extends ValueEqual {
  const ItemAction(
    this.kind, {
    required this.label,
    this.isHoverAction = false,
    this.isOff = false,
    this.offReason,
  }) : assert(isOff || offReason == null, 'only an action that is off has one');

  final ItemActionKind kind;
  final String label;

  /// Whether a row shows it too while the pointer is over it.
  final bool isHoverAction;

  /// Offered, but it cannot run now.
  final bool isOff;

  /// Why it is off; null when it is on, or when that is not known yet.
  final String? offReason;

  @override
  List<Object?> get fields => [kind, label, isHoverAction, isOff, offReason];
}

/// What [buildRowActions] has to know of an item.
final class ItemMenuFacts extends ValueEqual {
  const ItemMenuFacts({
    required this.availability,
    required this.downloadedCount,
    required this.offersConvert,
    this.conversion,
    this.isDamaged = false,
  });

  final PlaybackAvailability availability;

  /// How many of its tracks are on this device; null while unknown.
  final int? downloadedCount;

  final bool offersConvert;

  /// The job that is converting the track, queued or running.
  final ConversionJob? conversion;

  /// Whether the track's download is damaged.
  final bool isDamaged;

  @override
  List<Object?> get fields => [
    availability,
    downloadedCount,
    offersConvert,
    conversion,
    isDamaged,
  ];
}

/// The actions the item menu offers for [subject], in the menu's order. Playing
/// and queueing are off while nothing of it can play; Download again and Cancel
/// conversion are off offline. A picked list has no menu: a `TracksScope` is an
/// [ArgumentError].
List<ItemAction> buildRowActions(
  ItemMenuSubject subject,
  ItemMenuFacts facts,
) => throw UnimplementedError();
