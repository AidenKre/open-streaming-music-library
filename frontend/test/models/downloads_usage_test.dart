import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/downloads_usage.dart';

const _mb = 1024 * 1024;
const _gb = 1024 * _mb;

DownloadsUsage _taking(int? bytes) =>
    DownloadsUsage(trackCount: 70, bytes: bytes, quality: '192');

DownloadsUsage _tracks(int count, String? quality) =>
    DownloadsUsage(trackCount: count, bytes: 9000, quality: quality);

void main() {
  _roomTests();
  _tracksTextTests();
}

void _roomTests() {
  for (final (name, bytes, volumeBytes, text, share) in [
    ('both are known', 352 * _mb, 32 * _gb, '352 MB of 32 GB', 0.0107421875),
    ('the volume is not known', 352 * _mb, null, '352 MB', null),
    ('the room they take is not known', null, 32 * _gb, null, null),
    ('neither is known', null, null, null, null),
    ('they take none', 0, 32 * _gb, '0 bytes of 32 GB', 0.0),
  ]) {
    test('the text and the share of the room when $name', () {
      final usage = _taking(bytes);
      expect(usage.roomText(volumeBytes: volumeBytes), text);
      expect(usage.shareOf(volumeBytes: volumeBytes), share);
    });
  }
}

void _tracksTextTests() {
  for (final (count, quality, text) in [
    (70, '192', '70 tracks downloaded at 192 kbps'),
    (70, 'original', '70 tracks downloaded in original quality'),
    (70, null, '70 tracks downloaded'),
    (1, '320', '1 track downloaded at 320 kbps'),
    (0, null, '0 tracks downloaded'),
  ]) {
    test('$count downloads in the quality $quality read "$text"', () {
      expect(_tracks(count, quality).tracksText, text);
    });
  }
}
