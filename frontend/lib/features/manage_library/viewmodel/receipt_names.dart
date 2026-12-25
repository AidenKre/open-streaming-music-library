import 'package:riverpod/riverpod.dart';

/// The names of the tracks of the receipt [id], for one line that is cut at its
/// end; null until they are read, and when they could not be. To be watched by
/// the rows on screen only: each asks the server once while the page is open.
final receiptNamesProvider = Provider.autoDispose.family<String?, String>(
  (ref, id) => throw UnimplementedError(),
);
