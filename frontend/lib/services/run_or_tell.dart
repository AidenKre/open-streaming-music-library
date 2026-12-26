import 'package:riverpod/riverpod.dart';

/// Runs an action that the user asked for, also while another one is out, and
/// gives whether it went through. When it throws, the sentence `failure` is
/// shown and the log gets the kind of the error, never its text: that can hold
/// a path or SQL.
typedef RunOrTell =
    Future<bool> Function(
      Future<void> Function() action, {
      required String failure,
    });

/// Whoever reads it before the first wait can use it after its page has gone.
final runOrTellProvider = Provider<RunOrTell>(
  (ref) => throw UnimplementedError(),
);
