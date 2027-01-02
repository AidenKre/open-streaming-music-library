// The one table of the upload states: their names, which are stored and sent,
// their chips and their groups. Every name here is written by hand.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/models/upload_item_state.dart';

import '../helpers/upload_state_chips.dart';

/// Every group with the names of its states.
const _groups = <UploadStateGroup, Set<String>>{
  .ended: {'imported', 'duplicate', 'cancelled', 'expired'},
  .reviewable: {'review_ready', 'duplicate_conflict'},
  .awaitingBytes: {'allocated', 'transferring'},
  .otherDeviceWaiting: {'on_other_device', 'allocated', 'transferring'},
  .needsBytesHere: {
    'allocating',
    'needs_reselect',
    'allocated',
    'transferring',
  },
  .waitingForBytes: {'needs_reselect', 'allocated', 'transferring'},
  .awaitingOrReceivingBytes: {'allocated', 'receiving', 'transferring'},
  .pastTheirBytes: {
    'validating',
    'committing',
    'review_ready',
    'duplicate_conflict',
    'imported',
    'duplicate',
    'failed',
    'expired',
    'expanded',
    'review_submitted',
  },
  .serverDriven: {'receiving', 'validating', 'committing'},
  .failedForGood: {'failed', 'cancelled', 'expired'},
  .reviewAccepted: {
    'committing',
    'imported',
    'duplicate',
    'duplicate_conflict',
  },
  .inProgress: {
    'allocating',
    'allocated',
    'transferring',
    'receiving',
    'validating',
    'committing',
    'review_submitted',
  },
  .done: {'imported', 'duplicate', 'expanded'},
  .cancellable: {
    'allocating',
    'allocated',
    'transferring',
    'receiving',
    'validating',
    'review_ready',
    'failed',
    'duplicate_conflict',
    'source_changed',
    'needs_reselect',
    'rejected',
    'on_other_device',
  },
  .archiveChildValid: {
    'review_ready',
    'committing',
    'imported',
    'duplicate',
    'duplicate_conflict',
  },
  .reviewInFlight: {'review_submitted', 'committing'},
  .reviewResolved: {'imported', 'duplicate'},
  .noArrival: {'cancelled', 'cancelling', 'expired'},
  .unsent: {
    'allocating',
    'allocated',
    'receiving',
    'transferring',
    'needs_reselect',
    'source_changed',
  },
  .heldUnsent: {
    'allocated',
    'receiving',
    'transferring',
    'needs_reselect',
    'source_changed',
  },
  .pending: {'allocating', 'allocated', 'transferring', 'cancelling'},
  .quarantined: {'needs_reselect', 'source_changed', 'rejected'},
  .attention: {
    'failed',
    'rejected',
    'needs_reselect',
    'source_changed',
    'duplicate_conflict',
    'on_other_device',
  },
};

void main() {
  _nameTests();
  _groupTests();
  _chipTests();
}

void _nameTests() {
  test('the shared list of states names every state of the app and no other, '
      'but the one for a name that is not known', () {
    expect(chipOfState.keys.toSet(), {
      for (final state in UploadItemState.values)
        if (state != UploadItemState.unknown) state.wireName,
    });
  });

  test('each stored name is read as its own state, and any other as one that '
      'is not known', () {
    final read = {
      for (final name in chipOfState.keys) name: UploadItemState.of(name),
    };
    for (final MapEntry(key: name, value: state) in read.entries) {
      expect(state.wireName, name);
    }
    for (final other in ['teleporting', '', 'Imported', 'reviewReady']) {
      expect(UploadItemState.of(other), UploadItemState.unknown, reason: other);
    }
  });
}

void _groupTests() {
  test('every group holds exactly its states, whichever side is asked', () {
    expect(_groups.keys.toSet(), UploadStateGroup.values.toSet());
    for (final MapEntry(key: group, value: names) in _groups.entries) {
      expect(
        {for (final state in group.states) state.wireName},
        names,
        reason: group.name,
      );
      for (final name in [...chipOfState.keys, 'teleporting']) {
        expect(
          group.contains(UploadItemState.of(name)),
          names.contains(name),
          reason: '$name in ${group.name}',
        );
      }
    }
  });
}

void _chipTests() {
  test('every state and every group of uploads is under its chip', () {
    for (final MapEntry(key: name, value: chip) in chipOfState.entries) {
      expect(UploadItemState.of(name).chip, chip, reason: name);
      expect(SameStateUploads(UploadItemState.of(name)).chip, chip);
    }
    expect(UploadItemState.of('teleporting').chip, UploadFilter.all);
    expect(const RefusedReviewUploads().chip, UploadFilter.failed);
    expect(const WaitingForFolderUploads().chip, UploadFilter.waiting);
    expect(const OtherDeviceUploads('b-1').chip, UploadFilter.waiting);
  });
}
