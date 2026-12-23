import 'package:flutter/widgets.dart';

/// The ink of the second print of a [Slab]; [plain] has none.
enum SlabInk { first, second, plain }

/// The printed ground of what is primary or chosen: typed characters in the
/// colour of the text, struck over one another until they close, and under
/// them a second print in [ink], out of register.
///
/// It is as large as [child], which stands on it. The second print and the
/// worn edges reach past that, are not clipped and take no room and no press.
///
/// Text in [child] whose style names no colour is in the inverse text colour,
/// with a rim of the slab's paper round each letter that keeps it readable. A
/// style that names a colour or shadows of its own loses that.
///
/// The slab is printed once into an image. Equal slabs share it, and it is
/// disposed when the last of them goes or changes.
class Slab extends StatelessWidget {
  const Slab({
    super.key,
    this.ink = .first,
    this.fine = false,
    this.nearSecondPrint = false,
    this.seed = 0,
    required this.child,
  });

  final SlabInk ink;

  /// Whether the characters are the smaller ones. Those of a slab lower than
  /// 36 pixels always are.
  final bool fine;

  /// Whether the second print stands 3 pixels to the right and below, as at a
  /// tab, and not 5, as at a button.
  final bool nearSecondPrint;

  /// Wears the edges in another way, so that slabs side by side differ.
  final int seed;

  final Widget child;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
