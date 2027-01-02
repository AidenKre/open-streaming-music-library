import 'package:flutter/foundation.dart';
import 'package:frontend/services/credential_store.dart';
import 'package:riverpod/riverpod.dart';

/// What the diagnostics row observes: where the sign-in is stored. Read-only;
/// views never touch the store.
final credentialStorageStatusProvider =
    Provider<ValueListenable<CredentialStorageStatus>>(
      (ref) => ref.watch(credentialStoreProvider).status,
    );
