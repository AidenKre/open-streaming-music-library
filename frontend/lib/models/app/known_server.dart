import 'package:frontend/models/app/value_equal.dart';

/// A server this device has signed in to.
final class KnownServer extends ValueEqual {
  const KnownServer(this.address, {required this.signedInAtUtcMs});

  final String address;

  /// The time of the last sign-in, Unix milliseconds UTC.
  final int signedInAtUtcMs;

  @override
  List<Object?> get fields => [address, signedInAtUtcMs];
}
