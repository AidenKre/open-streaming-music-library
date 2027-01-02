import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/session/server_address.dart';

/// Typed text, the addresses it can mean, and whether each may be used where
/// https is required.
const _table = [
  (
    'music.example.com',
    {'https://music.example.com': true, 'http://music.example.com': false},
  ),
  (
    '  music.example.com/  ',
    {'https://music.example.com': true, 'http://music.example.com': false},
  ),
  (
    'localhost:8000',
    {'https://localhost:8000': true, 'http://localhost:8000': true},
  ),
  (
    '192.168.1.5:8000',
    {'https://192.168.1.5:8000': true, 'http://192.168.1.5:8000': false},
  ),
  ('https://music.example.com//', {'https://music.example.com': true}),
  ('https://music.example.com/osml/', {'https://music.example.com/osml': true}),
  ('http://localhost', {'http://localhost': true}),
  ('http://localhost:8000/', {'http://localhost:8000': true}),
  ('HTTP://LocalHost:8000', {'http://localhost:8000': true}),
  ('http://127.0.0.1:8000', {'http://127.0.0.1:8000': true}),
  ('http://[::1]:8000', {'http://[::1]:8000': true}),
  ('ftp://music.example.com', {'ftp://music.example.com': true}),
  ('http://music.example.com', {'http://music.example.com': false}),
  ('HTTP://music.example.com', {'http://music.example.com': false}),
  (' http://192.168.1.5:8000/ ', {'http://192.168.1.5:8000': false}),
  ('http://localhost.example.com', {'http://localhost.example.com': false}),
  ('http://localhost@example.com', {'http://localhost@example.com': false}),
  ('http://127.0.0.1.example.com', {'http://127.0.0.1.example.com': false}),
  ('http://127.0.0.2', {'http://127.0.0.2': false}),
  ('http://[::2]:8000', {'http://[::2]:8000': false}),
  ('http://[not-an-address', <String, bool>{}),
];

void main() {
  for (final (typed, meant) in _table) {
    test('"$typed"', () {
      final addresses = addressesToAsk(typed);
      expect(addresses, meant.keys);
      expect({
        for (final address in addresses)
          address: mayUseAddress(address, requiresHttps: true),
      }, meant);
      for (final address in addresses) {
        expect(mayUseAddress(address, requiresHttps: false), isTrue);
      }
    });
  }
}
