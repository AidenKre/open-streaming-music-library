import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/sync_line.dart';

void main() {
  test('a refusal with another sentence is another line', () {
    // Built at run time, so equality is never identity.
    SyncRefusedLine refused(String reason) =>
        SyncRefusedLine('The server said: $reason');

    expect(refused('no folder'), refused('no folder'));
    expect(refused('no folder').hashCode, refused('no folder').hashCode);
    expect(refused('no folder') == refused('disk full'), isFalse);
  });
}
