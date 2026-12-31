import 'dart:developer' as developer;

import 'package:riverpod/riverpod.dart';

/// Writes why something failed to the log.
typedef FailureLog =
    void Function(
      String message, {
      String name,
      Object? error,
      StackTrace? stackTrace,
    });

/// The log a failed play or queue action leaves its cause in, once: whoever
/// catches the error writes it there.
final failureLogProvider = Provider<FailureLog>((ref) => developer.log);
