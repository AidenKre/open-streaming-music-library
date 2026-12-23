// The first day of the week for locale names in each form the platform uses.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/first_weekday.dart';

void _regionTests() {
  test('a locale name gives its first day of the week', () {
    expect(firstWeekdayOfLocale('en_US'), DateTime.sunday);
    expect(firstWeekdayOfLocale('en-US'), DateTime.sunday);
    expect(firstWeekdayOfLocale('en_GB'), DateTime.monday);
    expect(firstWeekdayOfLocale('en-GB'), DateTime.monday);
    expect(firstWeekdayOfLocale('de_DE'), DateTime.monday);
    expect(firstWeekdayOfLocale('zz_ZZ'), DateTime.monday);
  });

  test('a name without a region starts on Monday', () {
    for (final name in ['', 'C', 'C.UTF-8', 'en', 'zh_Hant', 'not a locale']) {
      expect(firstWeekdayOfLocale(name), DateTime.monday, reason: name);
    }
  });
}

void _scriptAndPosixTests() {
  group('locale names with a script or codeset', () {
    test('a script subtag is skipped to find the region', () {
      expect(firstWeekdayOfLocale('zh_Hant_TW'), DateTime.sunday);
      expect(firstWeekdayOfLocale('zh-Hant-HK'), DateTime.sunday);
      expect(firstWeekdayOfLocale('zh_Hant_CN'), DateTime.monday);
    });

    test('a POSIX name keeps its region before the codeset or modifier', () {
      expect(firstWeekdayOfLocale('en_US.UTF-8'), DateTime.sunday);
      expect(firstWeekdayOfLocale('en_GB.UTF-8'), DateTime.monday);
      expect(firstWeekdayOfLocale('en_US@currency=EUR'), DateTime.sunday);
      expect(firstWeekdayOfLocale('en_US_POSIX'), DateTime.sunday);
    });
  });
}

void _saturdayFirstTests() {
  group('Saturday-first locales', () {
    test(
      'Arabic and Persian regions of the Saturday set start on Saturday',
      () {
        expect(firstWeekdayOfLocale('ar_EG'), DateTime.saturday);
        expect(firstWeekdayOfLocale('ar_DZ'), DateTime.saturday);
        expect(firstWeekdayOfLocale('fa_IR'), DateTime.saturday);
        expect(firstWeekdayOfLocale('ar-QA'), DateTime.saturday);
      },
    );

    test('the Emirates, beside them, start on Monday', () {
      expect(firstWeekdayOfLocale('ar-AE'), DateTime.monday);
    });
  });
}

void _sundayFirstTests() {
  group('Sunday-first regions a Monday default would miss', () {
    test('Hebrew, Arabic, South African, Portuguese, Colombian, Peruvian, '
        'Indonesian and Icelandic regions start on Sunday', () {
      expect(firstWeekdayOfLocale('he_IL'), DateTime.sunday);
      expect(firstWeekdayOfLocale('ar_SA'), DateTime.sunday);
      expect(firstWeekdayOfLocale('en_ZA'), DateTime.sunday);
      expect(firstWeekdayOfLocale('pt_PT'), DateTime.sunday);
      expect(firstWeekdayOfLocale('es_CO'), DateTime.sunday);
      expect(firstWeekdayOfLocale('es_PE'), DateTime.sunday);
      expect(firstWeekdayOfLocale('id_ID'), DateTime.sunday);
      expect(firstWeekdayOfLocale('is_IS'), DateTime.sunday);
    });
  });
}

void _fridayFirstTests() {
  test('the Maldives start on Friday', () {
    expect(firstWeekdayOfLocale('dv_MV'), DateTime.friday);
  });
}

void main() {
  _regionTests();
  _scriptAndPosixTests();
  _saturdayFirstTests();
  _sundayFirstTests();
  _fridayFirstTests();
}
