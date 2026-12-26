import 'package:frontend/services/remembered_ids.dart';
import 'package:riverpod/riverpod.dart';

/// The failed conversion jobs the person dismissed from the Conversions
/// page, kept on this device ([RememberedIds]).
abstract interface class DismissedConversionFailures {
  Future<Set<int>> read();
  Future<void> add(int jobId);
}

const dismissedConversionFailuresKey = 'dismissedConversionFailures';

class PrefsDismissedConversionFailures implements DismissedConversionFailures {
  PrefsDismissedConversionFailures(Ref ref)
    : _ids = RememberedIds(ref, dismissedConversionFailuresKey);

  final RememberedIds _ids;

  @override
  Future<Set<int>> read() async => {
    for (final id in await _ids.read()) ?int.tryParse(id),
  };

  @override
  Future<void> add(int jobId) => _ids.add('$jobId');
}

final dismissedConversionFailuresProvider =
    Provider<DismissedConversionFailures>(PrefsDismissedConversionFailures.new);
