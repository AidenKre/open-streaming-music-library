import 'package:frontend/models/app/known_server.dart';
import 'package:riverpod/riverpod.dart';

/// The servers this device signed in to, newest first, at most five. A log-out
/// and a reset keep the list.
class KnownServers {
  KnownServers(this._ref);

  final Ref _ref;

  /// The SharedPreferences key of the list.
  static const prefsKey = 'knownServers';

  /// Empty when nothing is stored or the stored list cannot be read.
  Future<List<KnownServer>> read() => throw UnimplementedError('$_ref');

  /// Puts [address] on top, without its user name. Never throws: a list that
  /// cannot be written stays as it was.
  Future<void> record(String address) => throw UnimplementedError();
}

final knownServersProvider = Provider<KnownServers>(KnownServers.new);
