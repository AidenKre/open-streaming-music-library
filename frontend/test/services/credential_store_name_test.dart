// The name under which `CredentialStore` keeps the sign-in in secure storage.
// Changing it signs out every install that uses secure storage.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/credential_store.dart';

import '../helpers/devices.dart';
import '../helpers/fake_secure_backend.dart';

void main() {
  test('the sign-in is stored as aidenmusic.credentials', () async {
    final dir = await Directory.systemTemp.createTemp('credential_store_name_');
    addTearDown(() => dir.delete(recursive: true));
    final secure = FakeSecureBackend();
    final store = CredentialStore(
      secure: secure,
      directory: dir,
      capabilities: iPhoneDevice,
    );

    await store.save(
      const Credentials(
        token: 'api-token-A',
        mediaToken: 'media-token-A',
        userId: 7,
        username: 'alice',
      ),
    );

    expect(secure.values.keys, ['aidenmusic.credentials']);
  });
}
