// The notice of what was not added of what the person picked. Files that are
// sent with an earlier upload are not among those left out: they have one line
// of their own.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_types.dart';
import 'package:frontend/services/uploads/uploads_notices.dart';

LeftOutFile _continued(String name) =>
    LeftOutFile(name, LeftOutReason.sentWithEarlierUpload);

void main() {
  _continuedTests();
}

void _continuedTests() {
  group('files that continue an earlier upload', () {
    test('are not counted or named as left out', () {
      final notice = leftOutNotice(
        leftOut: [
          _continued('c.flac'),
          const LeftOutFile('empty.flac', LeftOutReason.empty),
          _continued('b.flac'),
          _continued('a.flac'),
        ],
      )!;

      expect(notice.title, '1 file was left out');
      expect(notice.lines, [
        'empty.flac: The file is empty.',
        '3 files continue an earlier upload.',
      ]);
    });

    test('alone, they are the title and nothing else', () {
      final notice = leftOutNotice(
        leftOut: [_continued('a.flac'), _continued('b.flac')],
      )!;

      expect(notice.title, '2 files continue an earlier upload.');
      expect(notice.lines, isEmpty);
    });

    test('take none of the places of the files listed by name', () {
      final notice = leftOutNotice(
        unreadable: ['locked.flac'],
        leftOut: [
          for (var i = 0; i < 25; i++) _continued('c$i.flac'),
          for (var i = 0; i < 20; i++)
            LeftOutFile('e$i.flac', LeftOutReason.empty),
        ],
      )!;

      expect(notice.title, '21 files were left out');
      expect(notice.lines, hasLength(22));
      expect(notice.lines.first, "locked.flac: The file couldn't be read.");
      expect(notice.lines.sublist(19), [
        'e18.flac: The file is empty.',
        'and 1 more file',
        '25 files continue an earlier upload.',
      ]);
    });
  });
}
