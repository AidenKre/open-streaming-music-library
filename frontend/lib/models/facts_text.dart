import 'package:frontend/models/sample_rate_text.dart';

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

/// What is known of the audio of a file, as 'FLAC · 16 bit · 44.1 kHz'. A lossy
/// file has no bit depth: its bitrate stands in that place.
String? audioFormatText(
  String? codec, {
  int? bitDepth,
  num? bitrateKbps,
  int? sampleRateHz,
}) => joinKnownFacts([
  codec,
  if (bitDepth != null)
    formatBitDepth(bitDepth)
  else if (bitrateKbps != null)
    formatBitrate(bitrateKbps),
  if (sampleRateHz != null) formatSampleRate(sampleRateHz),
]);

/// '320 kbps'.
String formatBitrate(num kbps) => '${kbps.round()} kbps';
