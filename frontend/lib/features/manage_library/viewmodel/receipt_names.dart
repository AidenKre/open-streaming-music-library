import 'package:frontend/features/manage_library/viewmodel/deletions_reading.dart';
import 'package:frontend/models/deletion_history_text.dart';
import 'package:riverpod/riverpod.dart';

/// The names of the tracks of the receipt [id], for one line that is cut at its
/// end; null until they are read, and when they could not be. To be watched by
/// the rows on screen only: each
/// asks the server as [receiptJobProvider] does.
final receiptNamesProvider = Provider.autoDispose.family<String?, String>(
  (ref, id) => switch (ref.watch(receiptJobProvider(id)).value) {
    null => null,
    final job => trackNamesText([
      for (final item in job.items) item.serverTitle,
    ]),
  },
);
