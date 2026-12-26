import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/playback_availability.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/library_actions.dart';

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
    this.isOff = false,
    this.offReason,
  }) : assert(isOff || offReason == null, 'only an action that is off has one');

  final ItemActionKind kind;
  final String label;

  /// Offered, but it cannot run now.
  final bool isOff;

  /// Why it is off; null when it is on, or when that is not known yet.
  final String? offReason;

  @override
  List<Object?> get fields => [kind, label, isOff, offReason];
}

/// The actions that a row shows too while the pointer is over it, in order.
const hoverActions = [
  (kind: ItemActionKind.playNext, label: 'Play next'),
  (kind: ItemActionKind.addToQueue, label: '+ Queue'),
];

extension HoverAction on ItemActionKind {
  /// Puts an item in the queue, for the kinds of [hoverActions]. Null for every
  /// other kind.
  Future<PlaybackOutcome> Function(
    LibraryActionControls actions,
    LibraryScope scope, {
    bool downloadedOnly,
  })?
  get enqueue => switch (this) {
    ItemActionKind.playNext =>
      (actions, scope, {downloadedOnly = false}) =>
          actions.playNext(scope, downloadedOnly: downloadedOnly),
    ItemActionKind.addToQueue =>
      (actions, scope, {downloadedOnly = false}) =>
          actions.addToQueue(scope, downloadedOnly: downloadedOnly),
    ItemActionKind.play ||
    ItemActionKind.shuffle ||
    ItemActionKind.goToAlbum ||
    ItemActionKind.goToArtist ||
    ItemActionKind.download ||
    ItemActionKind.downloadAgain ||
    ItemActionKind.deleteDownload ||
    ItemActionKind.deleteDamagedFile ||
    ItemActionKind.getInfo ||
    ItemActionKind.convert ||
    ItemActionKind.cancelConversion ||
    ItemActionKind.removeFromQueue => null,
  };
}

/// What [buildRowActions] has to know of an item.
final class ItemMenuFacts extends ValueEqual {
  const ItemMenuFacts({
    required this.availability,
    required this.downloadedCount,
    required this.offersConvert,
    required this.isOffline,
    this.conversion,
    this.isDamaged = false,
    this.isCurrentEntry = false,
  });

  final PlaybackAvailability availability;

  /// How many of its tracks are on this device; null while unknown.
  final int? downloadedCount;

  final bool offersConvert;

  /// Whether the device has no connection. The `offline` of [availability] is
  /// true too while the server could not be checked.
  final bool isOffline;

  /// The job that is converting the track, queued or running.
  final ConversionJob? conversion;

  /// Whether the track's download is damaged.
  final bool isDamaged;

  /// Whether it is the entry the queue is at, which cannot be removed.
  final bool isCurrentEntry;

  @override
  List<Object?> get fields => [
    availability,
    downloadedCount,
    offersConvert,
    isOffline,
    conversion,
    isDamaged,
    isCurrentEntry,
  ];
}

/// The actions the item menu offers for [subject], in the menu's order. Playing
/// and queueing are off while nothing of it can play, Download again and Cancel
/// conversion offline, and Remove from queue for the current entry.
List<ItemAction> buildRowActions(ItemMenuSubject subject, ItemMenuFacts facts) {
  final scope = subject.scope;
  final isCollection = switch (scope) {
    AlbumScope() || ArtistScope() => true,
    TrackScope() => false,
    TracksScope() => subject.refusePickedList(),
  };
  return [
    ..._playActions(facts, offersShuffle: isCollection),
    if (scope.album != null) _goToAlbum,
    if (!isCollection && scope.artist != null) _goToArtist,
    ..._downloadActions(facts, isCollection: isCollection),
    if (isCollection && scope.artist != null) _goToArtist,
    if (!isCollection) ...[
      const ItemAction(ItemActionKind.getInfo, label: 'Get info'),
      ..._conversionActions(facts),
    ],
    if (subject is QueueEntrySubject)
      ItemAction(
        ItemActionKind.removeFromQueue,
        label: 'Remove from queue',
        isOff: facts.isCurrentEntry,
        offReason: facts.isCurrentEntry ? 'This is the current track.' : null,
      ),
  ];
}

const _goToAlbum = ItemAction(ItemActionKind.goToAlbum, label: 'Go to album');
const _goToArtist = ItemAction(
  ItemActionKind.goToArtist,
  label: 'Go to artist',
);

List<ItemAction> _playActions(
  ItemMenuFacts facts, {
  required bool offersShuffle,
}) {
  final isOff = !facts.availability.canPlay;
  final offReason = playOffReasonOf(
    facts.availability,
    isOffline: facts.isOffline,
  );
  ItemAction action(ItemActionKind kind, String label) =>
      ItemAction(kind, label: label, isOff: isOff, offReason: offReason);
  return [
    action(ItemActionKind.play, 'Play'),
    if (offersShuffle) action(ItemActionKind.shuffle, 'Shuffle'),
    for (final (:kind, :label) in hoverActions) action(kind, label),
  ];
}

List<ItemAction> _downloadActions(
  ItemMenuFacts facts, {
  required bool isCollection,
}) {
  if (facts.isDamaged) {
    return [
      _serverAction(
        ItemActionKind.downloadAgain,
        'Download again',
        facts: facts,
      ),
      const ItemAction(
        ItemActionKind.deleteDamagedFile,
        label: 'Delete damaged file',
      ),
    ];
  }
  return [
    if (facts.availability.canDownload)
      const ItemAction(ItemActionKind.download, label: 'Download'),
    if ((facts.downloadedCount ?? 0) > 0)
      ItemAction(
        ItemActionKind.deleteDownload,
        label: isCollection ? 'Delete downloads' : 'Delete download',
      ),
  ];
}

List<ItemAction> _conversionActions(ItemMenuFacts facts) => [
  if (facts.conversion != null)
    _serverAction(
      ItemActionKind.cancelConversion,
      'Cancel conversion',
      facts: facts,
    )
  else if (facts.offersConvert)
    const ItemAction(ItemActionKind.convert, label: 'Convert'),
];

ItemAction _serverAction(
  ItemActionKind kind,
  String label, {
  required ItemMenuFacts facts,
}) {
  final isOff = facts.availability.offline;
  return ItemAction(
    kind,
    label: label,
    isOff: isOff,
    offReason: switch (isOff) {
      false => null,
      true when facts.isOffline => unavailableOfflineMessage,
      true => unavailableUntilServerAnswersMessage,
    },
  );
}
