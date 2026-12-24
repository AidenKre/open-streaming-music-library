import 'package:flutter/widgets.dart';

/// As many of [facts] as fit on one line, from the first on, joined with ' · '
/// in one [Text]: '2019 · 11 tracks · 41 min · FLAC'.
///
/// A fact that does not fit is left out whole, with all after it and without a
/// mark in its place. Only a first one that is too long by itself is cut. A
/// screen reader hears all of them. Without facts it takes no room.
class AlbumFactsLine extends StatelessWidget {
  const AlbumFactsLine(this.facts, {super.key});

  final List<String> facts;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
