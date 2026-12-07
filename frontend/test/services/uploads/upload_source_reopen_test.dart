import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_source.dart';

// Independent fixtures (Python hashlib).
const _abcSha256 =
    'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('osml_upload_reopen_');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<File> write(String name, List<int> bytes) async {
    final file = File('${dir.path}/$name');
    await file.writeAsBytes(bytes);
    return file;
  }

  group('UploadSourceDescriptor', () {
    test('describes a source by path, length and digest', () async {
      final file = await write('song.flac', 'abc'.codeUnits);
      final source = await FileUploadSource.open(file.path);

      final descriptor = await UploadSourceDescriptor.of(source);

      expect(descriptor.path, file.path);
      expect(descriptor.length, 3);
      expect(descriptor.sha256, _abcSha256);
    });

    test('round-trips through the four upload_intents columns', () {
      const descriptor = UploadSourceDescriptor(
        path: '/tmp/a b/ü.flac',
        length: 12345,
        sha256: _abcSha256,
        mtimeMs: 1700000000123,
      );

      final back = UploadSourceDescriptor.fromColumns(
        sourcePath: descriptor.path,
        sourceMtimeMs: descriptor.mtimeMs,
        expectedLength: descriptor.length,
        expectedSha256: descriptor.sha256,
      );

      expect(back, isNotNull);
      expect(back!.path, descriptor.path);
      expect(back.length, descriptor.length);
      expect(back.sha256, descriptor.sha256);
      expect(back.mtimeMs, descriptor.mtimeMs);
    });

    test('a missing column means no descriptor (reselect), never zero', () {
      expect(
        UploadSourceDescriptor.fromColumns(
          sourcePath: null,
          sourceMtimeMs: null,
          expectedLength: 3,
          expectedSha256: _abcSha256,
        ),
        isNull,
      );
      expect(
        UploadSourceDescriptor.fromColumns(
          sourcePath: '',
          sourceMtimeMs: null,
          expectedLength: 3,
          expectedSha256: _abcSha256,
        ),
        isNull,
      );
      expect(
        UploadSourceDescriptor.fromColumns(
          sourcePath: '/tmp/x.flac',
          sourceMtimeMs: null,
          expectedLength: null,
          expectedSha256: _abcSha256,
        ),
        isNull,
      );
      expect(
        UploadSourceDescriptor.fromColumns(
          sourcePath: '/tmp/x.flac',
          sourceMtimeMs: null,
          expectedLength: 3,
          expectedSha256: null,
        ),
        isNull,
      );
    });

    test('toString does not carry the path', () {
      const descriptor = UploadSourceDescriptor(
        path: '/Users/me/secret/song.flac',
        length: 3,
        sha256: _abcSha256,
        mtimeMs: null,
      );
      expect(descriptor.toString(), isNot(contains('/Users/me')));
    });
  });
}
