// The Possible duplicates delete rules as pure model functions, with no
// manager or provider.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/duplicates/duplicates_delete_rules.dart';

import '../../helpers/duplicate_fixtures.dart';

DeleteJob _job(
  DeleteJobPhase phase,
  List<String> targets, {
  Map<String, DeleteItemStatus> items = const {},
  String op = 'op',
}) => DeleteJob(
  operationUuid: op,
  phase: phase,
  targets: [
    for (final t in targets) DeletionTargetDto(uuidId: t, baseRevision: 1),
  ],
  items: [
    for (final MapEntry(:key, :value) in items.entries)
      DeleteJobItem(
        uuid: key,
        baseRevision: 1,
        status: value,
        rawStatus: value.name,
        errorCode: null,
        tombstoneRevision: null,
        details: const [],
      ),
  ],
);

void main() {
  test('the key of a pair joins the two copies in the server\'s order', () {
    expect(dupPair('a1', 'b1').key, 'a1|b1');
    expect(dupPair('b1', 'a1').key, 'b1|a1');
  });

  group('jobFreesCopy: only a rejection or a positive "not deleted"', () {
    const notDeleted = {
      DeleteItemStatus.conflict,
      DeleteItemStatus.busy,
      DeleteItemStatus.failed,
    };
    for (final phase in DeleteJobPhase.values) {
      for (final status in DeleteItemStatus.values) {
        final frees =
            phase == DeleteJobPhase.rejected ||
            (phase.isTerminal && notDeleted.contains(status));
        test(
          '${phase.name} / ${status.name}: ${frees ? 'frees' : 'blocks'}',
          () {
            expect(
              jobFreesCopy(_job(phase, ['b1'], items: {'b1': status}), 'b1'),
              frees,
            );
          },
        );
      }
      final frees = phase == DeleteJobPhase.rejected;
      test('${phase.name} / no outcome for the copy: '
          '${frees ? 'frees' : 'blocks'}', () {
        expect(
          jobFreesCopy(
            _job(phase, ['b1'], items: {'x9': DeleteItemStatus.conflict}),
            'b1',
          ),
          frees,
        );
      });
    }
  });

  group('duplicateDeleteBlocked', () {
    final pair = dupPair('a1', 'b1');

    test('nothing known: not blocked', () {
      expect(
        duplicateDeleteBlocked(pair, jobs: {}, unfinishedKnown: true),
        isFalse,
      );
    });

    test('the server\'s unfinished deletions not read yet: blocked', () {
      expect(
        duplicateDeleteBlocked(pair, jobs: {}, unfinishedKnown: false),
        isTrue,
      );
    });

    test('any job on either copy that does not free it blocks', () {
      expect(
        duplicateDeleteBlocked(
          pair,
          jobs: {
            'op-1': _job(DeleteJobPhase.rejected, ['b1'], op: 'op-1'),
            'op-2': _job(DeleteJobPhase.running, ['a1'], op: 'op-2'),
          },
          unfinishedKnown: true,
        ),
        isTrue,
      );
      // A copy that is being deleted blocks every pair it is in, and only
      // those.
      final jobs = {
        'op': _job(DeleteJobPhase.running, ['b1']),
      };
      expect(
        [
          for (final other in [dupPair('b1', 'c1'), dupPair('a1', 'c1')])
            duplicateDeleteBlocked(other, jobs: jobs, unfinishedKnown: true),
        ],
        [true, false],
      );
    });
  });

  test('duplicateDeleteStatus: the newest job, the copy\'s outcome first', () {
    final pair = dupPair('a1', 'b1');
    final jobs = [
      _job(
        DeleteJobPhase.failed,
        ['b1'],
        items: {'b1': DeleteItemStatus.busy},
        op: 'op-1',
      ),
      _job(
        DeleteJobPhase.completed,
        ['a1'],
        items: {'a1': DeleteItemStatus.deleted},
        op: 'op-2',
      ),
    ];
    expect(duplicateDeleteStatus(pair, jobs), 'Deleted');
    expect(
      duplicateDeleteStatus(pair, jobs.take(1)),
      'Not deleted: the server was working on it',
    );
    expect(duplicateDeleteStatus(pair, const []), isNull);
    for (final (job, words) in [
      (_job(DeleteJobPhase.submitting, ['b1']), 'Sending to the server'),
      (
        _job(DeleteJobPhase.rejected, ['b1']),
        'The server refused this request. Nothing was deleted.',
      ),
      (_job(DeleteJobPhase.accepted, ['b1']), 'Accepted by the server'),
      (_job(DeleteJobPhase.running, ['x9']), null),
    ]) {
      expect(duplicateDeleteStatus(pair, [job]), words);
    }
  });
}
