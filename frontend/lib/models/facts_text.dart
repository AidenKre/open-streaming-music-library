/// The known [facts] on one line, with [separator] between them. A null or
/// blank fact is left out; null when none is known.
String? joinKnownFacts(List<String?> facts, {String separator = ' · '}) {
  final known = [
    for (final fact in facts)
      if (fact != null && fact.trim().isNotEmpty) fact,
  ];
  return known.isEmpty ? null : known.join(separator);
}

/// '16 bit'.
String formatBitDepth(int bits) => '$bits bit';
