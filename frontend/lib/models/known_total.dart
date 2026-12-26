/// The sum of [values]; null when any of them is unknown, because the sum of
/// the others would be too small.
int? knownTotal(Iterable<int?> values) {
  var total = 0;
  for (final value in values) {
    if (value == null) return null;
    total += value;
  }
  return total;
}
