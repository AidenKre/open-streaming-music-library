import 'package:frontend/models/upload_filter.dart';

/// Every state an upload item can be in, on the server or only here, and for
/// each the one chip of the Uploads list and the groups it belongs to.
enum UploadItemState {
  /// Stored here; the server does not know the file yet.
  allocating(
    'allocating',
    chip: .waiting,
    tallyGroup: null,
    groups: {.needsBytesHere, .inProgress, .cancellable, .unsent, .pending},
  ),
  allocated(
    'allocated',
    chip: .waiting,
    tallyGroup: .queued,
    groups: {
      .awaitingBytes,
      .otherDeviceWaiting,
      .needsBytesHere,
      .waitingForBytes,
      .awaitingOrReceivingBytes,
      .inProgress,
      .cancellable,
      .unsent,
      .heldUnsent,
      .pending,
    },
  ),

  /// This device sends the file.
  transferring(
    'transferring',
    chip: .uploading,
    tallyGroup: .uploading,
    groups: {
      .awaitingBytes,
      .otherDeviceWaiting,
      .needsBytesHere,
      .waitingForBytes,
      .awaitingOrReceivingBytes,
      .inProgress,
      .cancellable,
      .unsent,
      .heldUnsent,
      .pending,
    },
  ),
  receiving(
    'receiving',
    chip: .uploading,
    tallyGroup: .uploading,
    groups: {
      .awaitingOrReceivingBytes,
      .serverDriven,
      .inProgress,
      .cancellable,
      .unsent,
      .heldUnsent,
    },
  ),
  validating(
    'validating',
    chip: .uploading,
    tallyGroup: .waitingToCheck,
    groups: {.pastTheirBytes, .serverDriven, .inProgress, .cancellable},
  ),
  reviewReady(
    'review_ready',
    chip: .toReview,
    tallyGroup: .needReview,
    groups: {.reviewable, .pastTheirBytes, .cancellable},
  ),

  /// The review's answer waits for the server.
  reviewSubmitted(
    'review_submitted',
    chip: .uploading,
    tallyGroup: null,
    groups: {.pastTheirBytes, .inProgress, .reviewInFlight},
  ),
  committing(
    'committing',
    chip: .uploading,
    tallyGroup: .importing,
    groups: {
      .pastTheirBytes,
      .serverDriven,
      .reviewAccepted,
      .inProgress,
      .reviewInFlight,
    },
  ),
  imported(
    'imported',
    chip: .done,
    tallyGroup: .imported,
    groups: {.ended, .pastTheirBytes, .reviewAccepted, .done, .reviewResolved},
  ),
  duplicate(
    'duplicate',
    chip: .done,
    tallyGroup: .skipped,
    groups: {.ended, .pastTheirBytes, .reviewAccepted, .done, .reviewResolved},
  ),

  /// An unpacked ZIP.
  expanded(
    'expanded',
    chip: .done,
    tallyGroup: null,
    groups: {.pastTheirBytes, .done},
  ),
  failed(
    'failed',
    chip: .failed,
    tallyGroup: .failed,
    groups: {.pastTheirBytes, .failedForGood, .cancellable, .attention},
  ),
  duplicateConflict(
    'duplicate_conflict',
    chip: .toReview,
    tallyGroup: .needReview,
    groups: {
      .reviewable,
      .pastTheirBytes,
      .reviewAccepted,
      .cancellable,
      .attention,
    },
  ),
  expired(
    'expired',
    chip: .failed,
    tallyGroup: .expired,
    groups: {.ended, .pastTheirBytes, .failedForGood, .noArrival},
  ),
  cancelled(
    'cancelled',
    chip: .all,
    tallyGroup: .cancelled,
    groups: {.ended, .failedForGood, .noArrival},
  ),

  /// The person cancelled the file; the server was not told yet.
  cancelling(
    'cancelling',
    chip: .all,
    tallyGroup: null,
    groups: {.noArrival, .pending},
  ),
  sourceChanged(
    'source_changed',
    chip: .failed,
    tallyGroup: null,
    groups: {.cancellable, .unsent, .heldUnsent, .quarantined, .attention},
  ),
  needsReselect(
    'needs_reselect',
    chip: .failed,
    tallyGroup: null,
    groups: {
      .needsBytesHere,
      .waitingForBytes,
      .cancellable,
      .unsent,
      .heldUnsent,
      .quarantined,
      .attention,
    },
  ),
  rejected(
    'rejected',
    chip: .failed,
    tallyGroup: null,
    groups: {.cancellable, .quarantined, .attention},
  ),

  /// An adopted item that still needs its bytes: they are on the device it
  /// was picked on, never sent from here. Cancel only.
  onOtherDevice(
    'on_other_device',
    chip: .waiting,
    tallyGroup: null,
    groups: {.otherDeviceWaiting, .cancellable, .attention},
  ),

  /// A name that this version does not know. The row keeps the name.
  unknown('unknown', chip: .all, tallyGroup: null, groups: {});

  const UploadItemState(
    this.wireName, {
    required this.chip,
    required this.tallyGroup,
    required this.groups,
  });

  /// The state called [wireName]; [unknown] for any other name.
  factory UploadItemState.of(String wireName) =>
      _byWireName[wireName] ?? unknown;

  static final _byWireName = {
    for (final state in values) state.wireName: state,
  };

  /// The state's name on the server and in this device's rows.
  final String wireName;

  /// The chip an item is under by its state alone; [UploadFilter.all] = under
  /// All only.
  final UploadFilter chip;

  /// The group the server's tally counts a file in this state in; null when
  /// it is counted in none.
  final UploadTallyGroup? tallyGroup;
  final Set<UploadStateGroup> groups;
}

/// The groups of a tally of upload items, as the server counts them.
enum UploadTallyGroup {
  imported,
  skipped,
  needReview,
  failed,
  waitingToCheck,
  queued,
  uploading,
  importing,
  cancelled,
  expired,
}

/// What several places ask of an upload item's state. The states of a group
/// are those whose [UploadItemState.groups] name it.
enum UploadStateGroup {
  /// Nothing is left to do. An Uploads row in one of them offers Dismiss. An
  /// unpacked ZIP and a failed file are not ended: the server's list brings
  /// them back once this device holds no record of them.
  ended,

  /// The item needs a decision in the review.
  reviewable,

  /// An item still needs its bytes; a transfer's outcome is written only over
  /// these. [awaitingOrReceivingBytes] adds `receiving`.
  awaitingBytes,

  /// An adopted row that reads as sent by another device while its upload's
  /// files are seen arriving (besides `receiving`, always).
  otherDeviceWaiting,

  /// A file that needs its bytes from this device; the same file picked again
  /// takes its place.
  needsBytesHere,

  /// Those of [needsBytesHere] that the server was told of.
  waitingForBytes,

  /// An item still waiting for its bytes, or receiving them: the server still
  /// holds the file as sendable.
  awaitingOrReceivingBytes,

  /// A file the server has taken past its bytes. A file the server refused
  /// (`rejected`) or never had (`on_other_device`) is not one.
  pastTheirBytes,

  /// The server changes the state on its own (polled). `expanded` is ended:
  /// never polled, so a pruned batch cannot stall the poll.
  serverDriven,

  /// The server ended the item without importing it.
  failedForGood,

  /// A commit was acted on (a resolve-duplicate is acted on only by
  /// `duplicate`).
  reviewAccepted,

  /// The Uploads page counts the item as in progress. A file the user
  /// cancelled (`cancelling`, its server not told yet) counts as cancelled.
  inProgress,

  /// The Uploads page counts the item as done. Unlike [reviewResolved], with
  /// an unpacked archive (`expanded`).
  done,

  /// An Uploads row offers Cancel.
  cancellable,

  /// A review item whose answer is on its way.
  reviewInFlight,

  /// A review item that is done. Unlike [done], without `expanded`.
  reviewResolved,

  /// The item ends without its bytes arriving.
  noArrival,

  /// A row whose bytes on this device were not all sent yet. Unlike
  /// [pending], with `receiving`, `needs_reselect` and `source_changed`, and
  /// without `cancelling`.
  unsent,

  /// Those of [unsent] that the server knows: a run's Cancel cancels them.
  heldUnsent,

  /// The uploads diagnostics row counts the item as pending.
  pending,

  /// A file held back until the user acts (the diagnostics row's quarantined
  /// count).
  quarantined,

  /// Failed, refused, or waiting for the user.
  attention;

  Set<UploadItemState> get states => {
    for (final state in UploadItemState.values)
      if (contains(state)) state,
  };

  bool contains(UploadItemState state) => state.groups.contains(this);

  /// How many of the items in [byState] are in the group.
  int countIn(Map<UploadItemState, int> byState) =>
      states.fold(0, (sum, state) => sum + (byState[state] ?? 0));
}

extension UploadItemStateNames on Iterable<UploadItemState> {
  Iterable<String> get wireNames => map((state) => state.wireName);
}
