/// [hz] in kilohertz with at most one decimal: '44.1 kHz', '48 kHz'.
String formatSampleRate(int hz) {
  var khz = (hz / 1000).toStringAsFixed(1);
  if (khz.endsWith('.0')) khz = khz.substring(0, khz.length - 2);
  return '$khz kHz';
}
