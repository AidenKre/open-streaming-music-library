/// What [load] gives. If it ends with an [Interrupted], it is made once more
/// after a [reset], unless it is not [stillWanted]: the error then goes on.
///
/// just_audio fails a load that comes while its native player still starts up
/// for an earlier one, together with that one, and every later load too until a
/// stop resets it.
Future<T> loadAgainAfter<Interrupted extends Object, T>(
  Future<T> Function() load, {
  required Future<void> Function() reset,
  required bool Function() stillWanted,
}) async {
  try {
    return await load();
  } on Interrupted {
    if (!stillWanted()) rethrow;
    await reset();
    if (!stillWanted()) rethrow;
    return await load();
  }
}
