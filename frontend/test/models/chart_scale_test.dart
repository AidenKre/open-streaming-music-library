// The unit, the rounded top and the numbers of a bar chart.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/chart_scale.dart';

const _minute = 60.0;
const _hour = 3600.0;
const _day = 86400.0;

ChartScale _scale(List<double> seconds) => ChartScale.of(seconds)!;

void _unitTests() {
  group('the unit of a chart', () {
    test('is minutes while the largest value is under 100 of them', () {
      expect(_scale([5999]).unit, ChartUnit.minutes);
      expect(_scale([6000]).unit, ChartUnit.hours);
    });

    test('is hours while the largest value is under 100 of them', () {
      expect(_scale([359999]).unit, ChartUnit.hours);
      expect(_scale([360000]).unit, ChartUnit.days);
      expect(_scale([360 * _day]).unit, ChartUnit.days);
    });

    test('follows the largest value wherever it stands, not the sum', () {
      final scale = _scale([30 * _minute, 5 * _hour, 0, 90 * _minute]);
      expect(scale.unit, ChartUnit.hours);
      expect(scale.numberOf(30 * _minute), '0.5');
      expect(scale.numberOf(5 * _hour), '5');
      expect(scale.numberOf(90 * _minute), '1.5');
      expect(
        _scale([50 * _minute, 50 * _minute, 50 * _minute]).unit,
        ChartUnit.minutes,
      );
    });
  });
}

void _numberTests() {
  group('the number at a bar', () {
    test('is rounded: whole minutes, one decimal for hours and days', () {
      expect(_scale([24.6 * _minute]).numberOf(24.6 * _minute), '25');
      expect(_scale([474 * _minute]).numberOf(474 * _minute), '7.9');
      expect(_scale([412 * _hour]).numberOf(412 * _hour), '17.2');
    });

    test('has no decimal when it is whole, also after rounding', () {
      final scale = _scale([40 * _hour]);
      expect(scale.numberOf(18 * _hour), '18');
      expect(scale.numberOf(18.5 * _hour), '18.5');
      expect(scale.numberOf(18.04 * _hour), '18');
      expect(scale.numberOf(0), '0');
      expect(scale.labels, ['0', '20', '40']);
      expect(_scale([3 * _hour]).labels, ['0', '1.5', '3']);
    });

    test('under the limit of its unit does not read as 100', () {
      expect(_scale([5999]).numberOf(5999), '99');
      expect(_scale([359999]).numberOf(359999), '99.9');
      expect(_scale([99.99 * _day]).numberOf(99.99 * _day), '99.9');
      expect(_scale([100 * _day]).numberOf(100 * _day), '100');
    });
  });
}

void _topTests() {
  group('the scale', () {
    test('has 0, half and a rounded top', () {
      expect(_scale([24 * _minute]).labels, ['0', '15', '30']);
      expect(_scale([88 * _minute]).labels, ['0', '50', '100']);
      expect(_scale([7.9 * _hour]).labels, ['0', '4', '8']);
      expect(_scale([38 * _hour]).labels, ['0', '20', '40']);
      expect(_scale([17.2 * _day]).labels, ['0', '10', '20']);
      expect(_scale([101 * _day]).labels, ['0', '100', '200']);
    });

    test('ends at the largest value when that is round, and past it when it '
        'is just over', () {
      expect(_scale([80 * _minute]).top, 80);
      expect(_scale([80 * _minute + 1]).top, 100);
      expect(_scale([10 * _hour]).top, 10);
      expect(_scale([10 * _hour + 1]).top, 20);
    });

    test('of a few minutes tells its half from its top', () {
      expect(_scale([18]).labels, ['0', '1', '2']);
      expect(_scale([2 * _minute]).labels, ['0', '1', '2']);
      expect(_scale([2 * _minute + 1]).labels, ['0', '2', '4']);
      expect(_scale([5 * _minute]).labels, ['0', '3', '6']);
      expect(_scale([10 * _minute]).labels, ['0', '5', '10']);
    });

    test('is never below the largest value, from a split second to a year', () {
      for (var seconds = 0.001; seconds < 366 * _day; seconds *= 1.013) {
        final share = _scale([seconds]).shareOf(seconds);
        expect(share, lessThanOrEqualTo(1), reason: '$seconds s');
        // Under 2 minutes the scale does not shrink further.
        if (seconds >= 2 * _minute) {
          expect(share, greaterThanOrEqualTo(0.5), reason: '$seconds s');
        }
      }
    });

    test('gives each bar its share of the top', () {
      final scale = _scale([20 * _minute, 5 * _minute, 0]);
      expect(scale.shareOf(20 * _minute), 1);
      expect(scale.shareOf(5 * _minute), 0.25);
      expect(scale.shareOf(0), 0);
    });

    test('of a chart without listens does not exist', () {
      expect(ChartScale.of([]), isNull);
      expect(ChartScale.of([0, 0, 0]), isNull);
      expect(ChartScale.of([0, 0.5, 0]), isNotNull);
    });
  });
}

void _middleTests() {
  test('the middle number of the scale is exactly half of its top, whatever '
      'the largest value is', () {
    for (var seconds = 1.0; seconds < 366 * _day; seconds *= 1.013) {
      final labels = _scale([seconds]).labels.map(double.parse).toList();
      expect(labels[1] * 2, labels[2], reason: '$seconds s');
    }
  });
}

void main() {
  _unitTests();
  _numberTests();
  _topTests();
  _middleTests();
}
