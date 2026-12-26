import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/cover_size.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';

void main() {
  test('coverArtUrl is the original picture, or a thumbnail by its width', () {
    final api = testApiClient(
      'http://localhost:8000',
      MockClient((_) async => Response('', 500)),
    );
    const original = 'http://localhost:8000/cover_art/7';

    expect(api.coverArtUrl(7), original);
    expect(api.coverArtUrl(7, size: CoverSize.small), '$original?size=128');
    expect(api.coverArtUrl(7, size: CoverSize.large), '$original?size=512');
  });

  test('a slash at the end of the server address is not doubled', () {
    String cover(String address, {CoverSize? size}) => testApiClient(
      address,
      MockClient((_) async => Response('', 500)),
    ).coverArtUrl(7, size: size);

    expect(cover('http://nas:8000/'), 'http://nas:8000/cover_art/7');
    expect(
      cover('https://music.example.com/osml/', size: CoverSize.small),
      'https://music.example.com/osml/cover_art/7?size=128',
    );
  });
}
