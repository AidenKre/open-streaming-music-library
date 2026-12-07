import 'dart:math';

/// A generator whose first `nextInt` answer is scripted (the first pick of a
/// collection shuffle); every later draw comes from [_rest]. [firstMax] holds
/// the bound the first draw was asked for, null until it is drawn.
class FirstPickRandom implements Random {
  FirstPickRandom(this._first, this._rest);
  final int Function(int max) _first;
  final Random _rest;
  int? firstMax;

  @override
  int nextInt(int max) {
    if (firstMax == null) {
      firstMax = max;
      return _first(max);
    }
    return _rest.nextInt(max);
  }

  @override
  double nextDouble() => _rest.nextDouble();

  @override
  bool nextBool() => _rest.nextBool();
}
