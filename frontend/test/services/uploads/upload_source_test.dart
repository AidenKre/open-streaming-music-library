// The descriptor stored with an upload records the file's modification time,
// so a later preparation can recognise an unchanged file without reading it.
// The path and the time are two plain columns; a missing time reads as "not
// known".
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_source.dart';

const _sha = 'abababababababababababababababababababababababababababababababab';

void main() {
  test(
    'the four columns give the descriptor, the modification time included',
    () {
      final back = UploadSourceDescriptor.fromColumns(
        sourcePath: '/music/a.flac',
        sourceMtimeMs: 1700000000123,
        expectedLength: 3,
        expectedSha256: _sha,
      );

      expect(back!.path, '/music/a.flac');
      expect(back.mtimeMs, 1700000000123);
      expect(back.length, 3);
      expect(back.sha256, _sha);
    },
  );

  test('a null modification time reads as unknown, not as zero', () {
    final back = UploadSourceDescriptor.fromColumns(
      sourcePath: '/music/a.flac',
      sourceMtimeMs: null,
      expectedLength: 3,
      expectedSha256: _sha,
    );

    expect(back, isNotNull);
    expect(back!.path, '/music/a.flac');
    expect(back.mtimeMs, isNull);
  });

  test('a null or empty path, a null length or a null digest gives no '
      'descriptor', () {
    for (final path in [null, '']) {
      expect(
        UploadSourceDescriptor.fromColumns(
          sourcePath: path,
          sourceMtimeMs: 42,
          expectedLength: 3,
          expectedSha256: _sha,
        ),
        isNull,
        reason: 'path $path',
      );
    }
    expect(
      UploadSourceDescriptor.fromColumns(
        sourcePath: '/music/a.flac',
        sourceMtimeMs: 42,
        expectedLength: null,
        expectedSha256: _sha,
      ),
      isNull,
    );
    expect(
      UploadSourceDescriptor.fromColumns(
        sourcePath: '/music/a.flac',
        sourceMtimeMs: 42,
        expectedLength: 3,
        expectedSha256: null,
      ),
      isNull,
    );
  });
}
