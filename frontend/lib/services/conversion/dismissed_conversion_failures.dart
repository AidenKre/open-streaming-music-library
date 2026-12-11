import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:frontend/providers/providers.dart';

/// The failed conversion jobs the person dismissed from the Conversions
/// page, kept on this device so a dismissed failure is not shown again after
/// a restart. The local reset removes every SharedPreferences key, so a new
/// binding starts with none.
abstract interface class DismissedConversionFailures {
  Future<Set<int>> read();
  Future<void> add(int jobId);
}

const dismissedConversionFailuresKey = 'dismissedConversionFailures';

class PrefsDismissedConversionFailures implements DismissedConversionFailures {
  PrefsDismissedConversionFailures(this._ref);

  final Ref _ref;

  @override
  Future<Set<int>> read() async {
    final prefs = await _ref.read(sharedPreferencesProvider.future);
    return {
      for (final entry
          in prefs.getStringList(dismissedConversionFailuresKey) ??
              const <String>[])
        if (int.tryParse(entry) case final id?) id,
    };
  }

  @override
  Future<void> add(int jobId) async {
    final prefs = await _ref.read(sharedPreferencesProvider.future);
    final ids = await read()
      ..add(jobId);
    final saved = await prefs.setStringList(dismissedConversionFailuresKey, [
      for (final id in ids) '$id',
    ]);
    if (!saved) throw StateError('not saved');
  }
}

final dismissedConversionFailuresProvider =
    Provider<DismissedConversionFailures>(PrefsDismissedConversionFailures.new);
