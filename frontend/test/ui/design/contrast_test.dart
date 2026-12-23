import 'dart:math';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/osml_themes.dart';

/// What the pages are printed on.
const List<OsmlColor> _grounds = [.background, .panel, .panelAlt, .selection];

/// What may stand on what, in every theme, with the least contrast between the
/// two. `steps` are the type steps a text may have there; none where only
/// lines and shapes stand.
const _pairs =
    <
      ({
        List<OsmlColor> inks,
        List<OsmlColor> grounds,
        double least,
        List<OsmlType> steps,
      })
    >[
      (
        inks: [
          .text,
          .textMuted,
          .firstInk,
          .secondInk,
          .tap,
          .error,
          .success,
          .warning,
        ],
        grounds: _grounds,
        least: 4.5,
        steps: OsmlType.values,
      ),
      (
        inks: [.textInverse],
        grounds: [.text, .firstInk, .secondInk, .tap],
        least: 4.5,
        steps: OsmlType.values,
      ),
      (
        inks: [.text, .textInverse],
        grounds: [.firstInkPlate, .secondInkPlate],
        least: 3,
        steps: [
          .heading,
          .displaySmall,
          .displayCompact,
          .display,
          .displayLarge,
          .displayPlayer,
        ],
      ),
      (inks: [.borderStrong], grounds: _grounds, least: 3, steps: []),
    ];

/// What carries no meaning, so that nobody has to see it.
const _decoration = {OsmlColor.border};

/// The contrast ratio of WCAG 2, from 1 to 21.
double _contrast(Color a, Color b) {
  final (first, second) = (a.computeLuminance(), b.computeLuminance());
  return (max(first, second) + 0.05) / (min(first, second) + 0.05);
}

/// The least contrast a text in [step] needs: large headlines need less.
double _leastFor(OsmlType step, OsmlTokens osml) =>
    step.typeface == .headline && osml.type(step).fontSize! >= 22 ? 3 : 4.5;

void main() {
  _pairTests();
  _shadeTests();
  _hueTests();
}

void _pairTests() {
  test('every colour is in a pair or is decoration, and each pair has its '
      'contrast in both themes', () {
    final paired = {
      for (final pair in _pairs) ...[...pair.inks, ...pair.grounds],
    };
    expect(paired.intersection(_decoration), isEmpty);
    expect({...paired, ..._decoration}, OsmlColor.values.toSet());

    for (final MapEntry(key: theme, value: osml) in osmlThemes.entries) {
      for (final (:inks, :grounds, :least, :steps) in _pairs) {
        for (final (ink, ground) in [
          for (final ink in inks)
            for (final ground in grounds) (ink, ground),
        ]) {
          expect(
            _contrast(osml.color(ink), osml.color(ground)),
            greaterThanOrEqualTo(least),
            reason: '${ink.name} on ${ground.name}, $theme',
          );
        }
        for (final step in steps) {
          expect(
            least,
            greaterThanOrEqualTo(_leastFor(step, osml)),
            reason: '${step.name} on ${grounds.first.name}, $theme',
          );
        }
      }
    }
  });
}

void _shadeTests() {
  test('from the background to the text each colour is lighter in the dark '
      'theme and darker in the light one', () {
    const List<OsmlColor> fromBackground = [
      .background,
      .panel,
      .panelAlt,
      .selection,
      .border,
      .borderStrong,
      .textMuted,
      .text,
    ];
    List<OsmlColor> darkestFirst(OsmlTokens osml) => [...fromBackground]
      ..sort(
        (a, b) => osml
            .color(a)
            .computeLuminance()
            .compareTo(osml.color(b).computeLuminance()),
      );

    expect(darkestFirst(OsmlTokens.dark), fromBackground);
    expect(darkestFirst(OsmlTokens.light), fromBackground.reversed);
  });
}

void _hueTests() {
  test('each ink has the same hue in both themes', () {
    double hue(OsmlTokens osml, OsmlColor ink) =>
        HSLColor.fromColor(osml.color(ink)).hue;

    for (final ink in <OsmlColor>[
      .firstInk,
      .secondInk,
      .tap,
      .error,
      .success,
      .warning,
    ]) {
      expect(
        hue(OsmlTokens.light, ink),
        closeTo(hue(OsmlTokens.dark, ink), 10),
        reason: ink.name,
      );
    }
  });
}
