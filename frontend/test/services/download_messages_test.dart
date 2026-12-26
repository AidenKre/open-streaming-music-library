import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/library_actions.dart';

import '../helpers/fake_recents_pager.dart';

void main() {
  _deleteLabelTests();
  test('a queued download is told as one for a track, as several else', () {
    String queued(LibraryScope scope) =>
        downloadResultMessage(scope, (queued: 1, underWay: 2));
    expect(queued(TrackScope(track('a'))), 'Download queued.');
    for (final scope in [
      const AlbumScope(artistId: 4, albumId: 9),
      const ArtistScope(artistId: 4),
      TracksScope([track('a'), track('b')]),
    ]) {
      expect(queued(scope), 'Downloads queued.');
    }
  });

  test('a download that queued nothing says that all of it is on the device, '
      'or that what is not is downloading', () {
    for (final scope in [
      const AlbumScope(artistId: 4, albumId: 9),
      TrackScope(track('a')),
    ]) {
      expect(
        downloadResultMessage(scope, (queued: 0, underWay: 0)),
        'Already on this device.',
      );
      expect(
        downloadResultMessage(scope, (queued: 0, underWay: 1)),
        'Already downloading.',
      );
    }
  });

  _promptTests();
  _unfinishedTests();
  _reasonTests();
  _redownloadTests();
}

void _redownloadTests() {
  test(
    'large counts of re-downloads that could not be queued have a comma',
    () {
      expect(
        redownloadResultMessage((failed: 1200, total: 5012)),
        "Couldn't queue re-download for 1,200 of 5,012 tracks.",
      );
    },
  );
}

void _unfinishedTests() {
  test('the question before a delete also says how many downloads it '
      'cancels', () {
    for (final (unfinished, sentence) in [
      (1, '1 download that has not finished is cancelled too.'),
      (1234, '1,234 downloads that have not finished are cancelled too.'),
    ]) {
      final prompt = deleteDownloadsPrompt(
        2,
        unfinished: unfinished,
        onConfirm: () {},
        onCancel: () {},
      );
      expect(prompt.title, 'Delete 2 downloads?');
      expect(
        prompt.body,
        'They are removed from this device only. The tracks stay in your '
        'library. $sentence',
      );
    }
  });
}

const _noAnswer = 'Unavailable until the server answers';

void _reasonTests() {
  test('online, while the server could not be checked, no reason why nothing '
      'plays says offline', () {
    expect(
      playbackOutcomeMessage(const RejectedUnplayableOffline(isOffline: false)),
      _noAnswer,
    );
    String? ofList({required bool isOffline, required bool? canPlay}) =>
        playOffReasonOfList(
          isOffline: isOffline,
          onlyDownloadsPlay: true,
          canPlay: canPlay,
        );
    expect(ofList(isOffline: false, canPlay: false), _noAnswer);
    expect(
      ofList(isOffline: true, canPlay: false),
      'Nothing here plays offline.',
    );
    expect(ofList(isOffline: false, canPlay: true), isNull);
    expect(ofList(isOffline: false, canPlay: null), isNull);
    expect(
      playOffReasonOfList(
        isOffline: false,
        onlyDownloadsPlay: false,
        canPlay: false,
      ),
      isNull,
      reason: 'the list has no tracks',
    );
  });
}

void _promptTests() {
  test('the question before a delete names the number and says what stays', () {
    for (final (count, title, body) in [
      (
        1,
        'Delete 1 download?',
        'It is removed from this device only. The track stays in your library.',
      ),
      (
        1234,
        'Delete 1,234 downloads?',
        'They are removed from this device only. The tracks stay in your '
            'library.',
      ),
    ]) {
      final answers = <String>[];
      final prompt = deleteDownloadsPrompt(
        count,
        unfinished: 0,
        onConfirm: () => answers.add('confirm'),
        onCancel: () => answers.add('cancel'),
      );
      expect(prompt.title, title);
      expect(prompt.body, body);
      expect(prompt.confirmLabel, 'Delete');
      expect(prompt.destructive, isTrue);
      prompt.onCancel();
      prompt.onConfirm();
      expect(answers, ['cancel', 'confirm']);
    }
  });
}

void _deleteLabelTests() {
  test(
    'the button that deletes downloads has the exact number up to 9,999, and '
    'there is none for 0 or while the number is not known',
    () {
      for (final (count, label) in const [
        (null, null),
        (0, null),
        (1, 'Delete 1 download'),
        (41, 'Delete 41 downloads'),
        (9999, 'Delete 9,999 downloads'),
        (10000, 'Delete 10k+ downloads'),
      ]) {
        expect(deleteDownloadsLabel(count), label, reason: '$count');
      }
    },
  );
}
