import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/track_selection.dart';

void main() {
  _remainingCopyTests();
  _listenerTests();
}

void _listenerTests() {
  test('requests for the same tracks are the same, whoever is told of the '
      'changes', () {
    DeletionRequest request(void Function(TrackSelection)? onChanged) =>
        DeletionRequest(const [
          SelectedTrack(uuid: 'b', baseRevision: 3),
        ], onSelectionChanged: onChanged);

    expect(request((_) {}), request((_) {}));
    expect(request((_) {}), request(null));
  });
}

void _remainingCopyTests() {
  const tracks = [
    SelectedTrack(uuid: 'b', baseRevision: 3),
    SelectedTrack(uuid: 'a', baseRevision: 5),
  ];

  test('a request cannot list the copy that must remain, at any revision', () {
    for (final revision in [5, 6]) {
      expect(
        () => DeletionRequest(
          tracks,
          mustRemain: SelectedTrack(uuid: 'a', baseRevision: revision),
        ),
        throwsArgumentError,
      );
    }
  });

  test('requests differ in the copy that must remain and in its revision', () {
    DeletionRequest request(SelectedTrack? mustRemain) =>
        DeletionRequest(tracks, mustRemain: mustRemain);
    const copy = SelectedTrack(uuid: 'k', baseRevision: 4);

    expect(request(copy), request(copy));
    expect(request(copy), isNot(request(null)));
    expect(
      request(copy),
      isNot(request(const SelectedTrack(uuid: 'k', baseRevision: 5))),
    );
  });
}
