import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/session/server_name.dart';

void main() {
  _nameTests();
}

void _nameTests() {
  test('a server is known by its host, with the port that its address has', () {
    for (final (address, name) in const [
      ('https://music.example.net', 'music.example.net'),
      ('https://music.example.net/', 'music.example.net'),
      ('https://music.example.net/osml/api?a=b', 'music.example.net'),
      ('https://music.example.net:8443', 'music.example.net:8443'),
      ('http://192.168.1.20:8000/', '192.168.1.20:8000'),
      ('http://[fd00::20]:8000', '[fd00::20]:8000'),
      ('https://ann:secret@music.example.net:8443', 'music.example.net:8443'),
      ('', null),
      ('http://[broken', null),
    ]) {
      expect(serverNameOf(address), name, reason: address);
    }
  });
}
