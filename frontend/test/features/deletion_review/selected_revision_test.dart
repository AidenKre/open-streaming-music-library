// The revision that a track is deleted at.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/ui/selection/track_selection_controller.dart';

import '../../helpers/delete_jobs_harness.dart';
import 'deletion_review_harness.dart';

void main() {
  _selectedRevisionTests();
}

/// Selects the tracks of [revisions] as the library has them, at those
/// revisions.
Future<DeletionRequest> _selected(
  DeletionReviewHarness h,
  Map<String, int> revisions,
) async {
  final selection = TrackSelectionController();
  addTearDown(selection.dispose);
  for (final uuid in revisions.keys) {
    selection.toggle((await h.reads.getTrack(uuid))!);
  }
  final entries = selection.selection.entries;
  final Map<String, int> selected = {
    for (final it in entries) it.uuid: it.baseRevision,
  };
  expect(selected, revisions);
  return DeletionRequest(entries);
}

void _selectedRevisionTests() {
  test('a selected track is deleted at the revision it was selected at; one '
      'that the server has at a newer one by then is asked about '
      'again', () async {
    final h = await DeletionReviewHarness.create();
    final previewed = <(String, int)>[];
    h.serverSays({
      'c': (sent) {
        previewed.add(('c', sent));
        return previewTargetJson('c', sent, revision: 9);
      },
    });
    final review = await h.openReady(await _selected(h, {'c': 7}));
    review.commands.pressDelete();
    expect(previewed, [('c', 7)]);
    expect((review.state.canDelete, review.state.isSending), (false, false));
    expect(await h.sent(), isEmpty);
    review.commands.pressCancel();

    h.serverSays(const {});
    final again = await h.openReady(await _selected(h, {'c': 7, 'a': 5}));
    again.commands
      ..typeNumber('2')
      ..pressDelete();
    await again.shows((it) => !it.isOpen);
    expect(await h.sent(), [
      bodyOf([('c', 7), ('a', 5)]),
    ]);
  });
}
