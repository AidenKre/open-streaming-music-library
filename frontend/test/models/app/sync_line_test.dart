import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/sync_line.dart';

void main() {
  _sentenceTests();
  _equalityTests();
}

/// What a reader shows of [line]. It compiles only while no line but the empty
/// one can be without its sentence.
String _shownOf(SyncLine line) => switch (line) {
  NoSyncLine() => 'nothing',
  SyncingLine(:final message) ||
  SyncFailedLine(:final message) ||
  SyncRefusedLine(:final message) ||
  ServerRestoredLine(:final message) ||
  ListensRestoredLine(:final message) => message,
};

void _sentenceTests() {
  test('every line but the empty one has its sentence', () {
    expect(const NoSyncLine().message, isNull);
    expect(
      const [
        NoSyncLine(),
        SyncingLine(),
        SyncFailedLine(),
        SyncRefusedLine('The library on the server is damaged.'),
        ServerRestoredLine(),
        ListensRestoredLine(),
      ].map(_shownOf),
      [
        'nothing',
        'Syncing your library…',
        "Couldn't sync your library.",
        'The library on the server is damaged.',
        "The server's library looks restored from an older backup. This device "
            "can't sync with it until it is reset.",
        "The server's listening history looks restored from an older backup. "
            "This device can't load new listens from it until it is reset.",
      ],
    );
  });
}

void _equalityTests() {
  test('a refusal with another sentence is another line', () {
    // Built at run time, so equality is never identity.
    SyncRefusedLine refused(String reason) =>
        SyncRefusedLine('The server said: $reason');

    expect(refused('no folder'), refused('no folder'));
    expect(refused('no folder').hashCode, refused('no folder').hashCode);
    expect(refused('no folder') == refused('disk full'), isFalse);
  });
}
