/// An even random number from 0 to 1, always the same for the same [a], [b]
/// and [seed].
double noiseAt(int a, int b, int seed) {
  var mixed = (a * 374761393 + b * 668265263 + seed * 974634811) & 0x7FFFFFFF;
  mixed = ((mixed ^ (mixed >> 13)) * 1274126177) & 0x7FFFFFFF;
  mixed = ((mixed ^ (mixed >> 15)) * 2246822519) & 0x7FFFFFFF;
  return ((mixed ^ (mixed >> 16)) & 0xFFFFFF) / 0x1000000;
}

/// Noise from 0 to 1 that changes gradually over the plane, in blobs about one
/// unit wide.
double smoothNoiseAt(double x, double y, int seed) {
  final column = x.floor();
  final row = y.floor();
  double across(int row) => _between(
    noiseAt(column, row, seed),
    noiseAt(column + 1, row, seed),
    _eased(x - column),
  );
  return _between(across(row), across(row + 1), _eased(y - row));
}

double _between(double a, double b, double t) => a + (b - a) * t;

double _eased(double t) => t * t * (3 - 2 * t);
