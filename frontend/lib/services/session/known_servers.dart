import 'dart:convert';
import 'dart:developer' as developer;

import 'package:frontend/models/app/known_server.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/clock.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The servers this device signed in to, newest first, at most five. A log-out
/// and a reset keep the list.
class KnownServers {
  KnownServers(this._ref);

  final Ref _ref;

  /// The SharedPreferences key of the list.
  static const prefsKey = 'knownServers';
  static const _limit = 5;
  static const _address = 'address';
  static const _signedInAt = 'signedInAtUtcMs';

  /// Empty when nothing is stored or the stored list cannot be read.
  Future<List<KnownServer>> read() async =>
      _stored(await _ref.read(sharedPreferencesProvider.future));

  /// Puts [address] on top, without its user name. Never throws: a list that
  /// cannot be written is logged.
  Future<void> record(String address) async {
    try {
      final prefs = await _ref.read(sharedPreferencesProvider.future);
      final server = KnownServer(
        Uri.parse(address).replace(userInfo: '').toString(),
        signedInAtUtcMs: _ref.read(clockProvider).nowUtcMs(),
      );
      // Nothing is awaited between the read and the write, so that of two
      // sign-ins recorded at once neither is lost.
      final servers = [
        server,
        ..._stored(prefs).where((s) => s.address != server.address),
      ].take(_limit);
      final text = jsonEncode([
        for (final s in servers)
          {_address: s.address, _signedInAt: s.signedInAtUtcMs},
      ]);
      if (!await prefs.setString(prefsKey, text)) {
        throw StateError('not saved');
      }
    } catch (e) {
      developer.log(
        'known servers not written: ${e.runtimeType}',
        name: 'KnownServers',
      );
    }
  }

  static List<KnownServer> _stored(SharedPreferences prefs) {
    try {
      final text = prefs.getString(prefsKey);
      if (text == null) return const [];
      return [
        for (final entry in jsonDecode(text) as List<Object?>)
          switch (entry) {
            {_address: final String address, _signedInAt: final int at} =>
              KnownServer(address, signedInAtUtcMs: at),
            _ => throw const FormatException('not a known server'),
          },
      ];
    } catch (_) {
      return const [];
    }
  }
}

final knownServersProvider = Provider<KnownServers>(KnownServers.new);
