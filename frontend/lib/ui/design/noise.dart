/// An even random number from 0 to 1, always the same for the same [a], [b]
/// and [seed].
double noiseAt(int a, int b, int seed) {
  var mixed = (a * 374761393 + b * 668265263 + seed * 974634811) & 0x7FFFFFFF;
  mixed = ((mixed ^ (mixed >> 13)) * 1274126177) & 0x7FFFFFFF;
  mixed = ((mixed ^ (mixed >> 15)) * 2246822519) & 0x7FFFFFFF;
  return ((mixed ^ (mixed >> 16)) & 0xFFFFFF) / 0x1000000;
}
