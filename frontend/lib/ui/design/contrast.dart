import 'dart:math';
import 'dart:ui';

/// Whether [paper] is dark or light.
Brightness brightnessOf(Color paper) =>
    paper.computeLuminance() > 0.5 ? .light : .dark;

/// The contrast ratio of WCAG 2, from 1 to 21.
double contrastRatio(Color a, Color b) {
  final (first, second) = (a.computeLuminance(), b.computeLuminance());
  return (max(first, second) + 0.05) / (min(first, second) + 0.05);
}
