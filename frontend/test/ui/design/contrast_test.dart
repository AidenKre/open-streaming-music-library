import 'dart:math';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/contrast.dart';
import 'package:frontend/ui/design/rain_marks.dart';
import 'package:frontend/ui/design/rainfall.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/osml_themes.dart';

/// What the pages are printed on.
const List<OsmlColor> _grounds = [.background, .panel, .panelAlt, .selection];

/// The colours that are told apart by their hue.
final _inks = OsmlColor.textsOnPage.toSet().difference({
  OsmlColor.text,
  OsmlColor.textMuted,
});

/// What may stand on what, in every theme, with the least contrast between the
/// two. `steps` are all the type steps a text may have there; null where only
/// lines, shapes and the labels of disabled parts stand.
const _pairs =
    <
      ({
        List<OsmlColor> inks,
        List<OsmlColor> grounds,
        double least,
        List<OsmlType>? steps,
      })
    >[
      (
        inks: OsmlColor.textsOnPage,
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
          .displayEmptyCompact,
          .displayCompact,
          .display,
          .displayEmpty,
          .displayLarge,
          .displayPlayer,
        ],
      ),
      (inks: [.borderStrong], grounds: _grounds, least: 3, steps: null),
      (inks: [.textDisabled], grounds: _grounds, least: 2.8, steps: null),
    ];

/// What carries no meaning, so that nobody has to see it.
const _decoration = {
  OsmlColor.border,
  OsmlColor.shadow,
  OsmlColor.scrim,
  OsmlColor.bottomSheetScrim,
};

/// The least contrast a text in [step] needs: large headlines need less.
double _leastFor(OsmlType step, OsmlTokens osml) =>
    step.typeface == .headline && osml.type(step).fontSize! >= 22 ? 3 : 4.5;

void main() {
  _pairTests();
  _shadeTests();
  _hueTests();
  _rainTests();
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
      expect(
        contrastRatio(osml.color(.textMuted), osml.color(.textDisabled)),
        greaterThan(1.8),
        reason: 'a disabled label beside a muted one, $theme',
      );
      for (final (:inks, :grounds, :least, :steps) in _pairs) {
        for (final (ink, ground) in [
          for (final ink in inks)
            for (final ground in grounds) (ink, ground),
        ]) {
          expect(
            contrastRatio(osml.color(ink), osml.color(ground)),
            greaterThanOrEqualTo(least),
            reason: '${ink.name} on ${ground.name}, $theme',
          );
        }
        if (steps != null) {
          expect(steps, [
            for (final step in OsmlType.values)
              if (_leastFor(step, osml) <= least) step,
          ], reason: 'type steps on ${grounds.first.name}, $theme');
        }
      }
    }
  });
}

void _shadeTests() {
  test('from the background to the text each colour is lighter in the dark '
      'theme and darker in the light one', () {
    const List<OsmlColor> fromBackground = [
      ..._grounds,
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

    for (final ink in _inks) {
      expect(
        hue(OsmlTokens.light, ink),
        closeTo(hue(OsmlTokens.dark, ink), 10),
        reason: ink.name,
      );
    }
  });
}

LeastInk _leastInkOf(OsmlTokens osml) => LeastInk.on(
  osml.color(.background),
  firstInk: osml.color(.firstInk),
  secondInk: osml.color(.secondInk),
);

void _rainTests() {
  const List<OsmlColor> texts = [.text, .textMuted, .error, .success, .warning];

  test('a text keeps its contrast over a drop, a splash and the water of the '
      'rain on the background, in both themes', () {
    for (final MapEntry(key: theme, value: osml) in osmlThemes.entries) {
      final rain = Rainfall(
        const Size(390, 844),
        edge: 732,
        leastInk: _leastInkOf(osml),
      );
      final marks = [
        for (var second = 0; second < 20; second++) ...[
          for (final drop in rain.dropsAt(Duration(seconds: second))) ...drop,
          ...rain.waterAt(Duration(seconds: second)),
        ],
      ];
      for (final ink in const [OsmlColor.firstInk, OsmlColor.secondInk]) {
        final densest = [
          for (final mark in marks)
            if (mark.isFirstInk == (ink == .firstInk)) mark.opacity,
        ].reduce(max);
        final ground = Color.alphaBlend(
          osml.color(ink).withValues(alpha: densest),
          osml.color(.background),
        );
        for (final text in texts) {
          expect(
            contrastRatio(osml.color(text), ground),
            greaterThanOrEqualTo(4.5),
            reason: '${text.name} over the rain in ${ink.name}, $theme',
          );
        }
      }
    }
  });

  test('the least ink of a mark of rain can just be told from the background, '
      'in both themes', () {
    for (final MapEntry(key: theme, value: osml) in osmlThemes.entries) {
      for (final ink in const [OsmlColor.firstInk, OsmlColor.secondInk]) {
        final least = _leastInkOf(osml).orMore(0, isFirstInk: ink == .firstInk);
        final contrast = contrastRatio(
          Color.alphaBlend(
            osml.color(ink).withValues(alpha: least),
            osml.color(.background),
          ),
          osml.color(.background),
        );
        expect(
          contrast,
          inInclusiveRange(4.5, 5),
          reason: '${ink.name}, $theme',
        );
      }
    }
  });
}
