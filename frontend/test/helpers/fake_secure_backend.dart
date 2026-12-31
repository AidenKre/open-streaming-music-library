import 'dart:io';

import 'package:file/memory.dart' show MemoryFileSystem;
import 'package:flutter/services.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/credential_store.dart';

import 'devices.dart';

/// The real [CredentialStore] over a [FakeSecureBackend] and ordinary files
/// in [directory], on [device].
class FakeKeychainStore extends CredentialStore {
  FakeKeychainStore(
    FakeSecureBackend secure,
    Directory directory, {
    Capabilities device = macDevice,
    super.runProcess,
    super.deleteFile,
  }) : super(secure: secure, directory: directory, capabilities: device);
}

/// The real [CredentialStore] for a test. With no [directory] its files live
/// in its own memory filesystem: [read], [save] and [delete] run with
/// `File(path)` mapped there, because the store builds its `File`s itself.
/// With a [directory] it uses ordinary files. The owner-only chmod is
/// answered as successful, never run.
class TestCredentialStore extends FakeKeychainStore {
  TestCredentialStore({required FakeSecureBackend secure, Directory? directory})
    : this._(secure, directory, directory == null ? MemoryFileSystem() : null);

  TestCredentialStore._(
    FakeSecureBackend secure,
    Directory? directory,
    MemoryFileSystem? memory,
  ) : _memory = memory,
      super(
        secure,
        directory ?? memory!.directory('/credentials'),
        runProcess: (_, _) async => ProcessResult(0, 0, '', ''),
      );

  final MemoryFileSystem? _memory;

  Future<T> _files<T>(Future<T> Function() body) {
    final memory = _memory;
    if (memory == null) return body();
    return IOOverrides.runZoned(body, createFile: memory.file);
  }

  @override
  Future<Credentials?> read() => _files(super.read);

  @override
  Future<void> save(Credentials credentials) =>
      _files(() => super.save(credentials));

  @override
  Future<void> delete() => _files(super.delete);
}

/// An in-memory stand-in for the platform secure storage. Tests never touch
/// the real keychain.
class FakeSecureBackend implements SecureCredentialBackend {
  final Map<String, String> values = {};

  /// When set, the matching operation throws it (for example the macOS
  /// `-34018` "missing entitlement" error of an unsigned build).
  Object? readError;
  Object? writeError;
  Object? deleteError;

  final List<String> calls = [];

  /// Fails every operation like a keychain an ad-hoc build may not use.
  void makeUnusable() {
    final e = PlatformException(
      code: 'Unexpected security result code',
      message: 'Code: -34018, Message: A required entitlement isn\'t present.',
    );
    readError = e;
    writeError = e;
    deleteError = e;
  }

  @override
  Future<String?> read(String key) async {
    calls.add('read $key');
    if (readError != null) {
      Error.throwWithStackTrace(readError!, StackTrace.current);
    }
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    calls.add('write $key');
    if (writeError != null) {
      Error.throwWithStackTrace(writeError!, StackTrace.current);
    }
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    calls.add('delete $key');
    if (deleteError != null) {
      Error.throwWithStackTrace(deleteError!, StackTrace.current);
    }
    values.remove(key);
  }
}
