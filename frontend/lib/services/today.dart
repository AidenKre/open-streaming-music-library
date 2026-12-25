import 'package:riverpod/riverpod.dart';

/// Today on the listener's calendar, as a UTC midnight. It becomes the next day
/// at the listener's midnight, or once the app is in front again after that.
final todayProvider = Provider.autoDispose<DateTime>(
  (ref) => throw UnimplementedError(),
);
