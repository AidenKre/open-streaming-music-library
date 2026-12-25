import 'package:intl/locale.dart';

/// Regions whose weeks start on Sunday (`firstDay` "sun" of the `weekData` of
/// CLDR 48, as the two other days here).
const _sundayRegions = {
  'AG', 'AS', 'BD', 'BR', 'BS', 'BT', 'BW', 'BZ', 'CA', 'CO', 'DM', 'DO', //
  'ET', 'GT', 'GU', 'HK', 'HN', 'ID', 'IL', 'IN', 'IS', 'JM', 'JP', 'KE', //
  'KH', 'KR', 'LA', 'MH', 'MM', 'MO', 'MT', 'MX', 'MZ', 'NI', 'NP', 'PA', //
  'PE', 'PH', 'PK', 'PR', 'PT', 'PY', 'SA', 'SG', 'SV', 'TH', 'TT', 'TW', //
  'UM', 'US', 'VE', 'VI', 'WS', 'YE', 'ZA', 'ZW', //
};

/// Regions whose weeks start on Saturday.
const _saturdayRegions = {
  'AF', 'BH', 'DJ', 'DZ', 'EG', 'IQ', 'IR', 'JO', 'KW', 'LY', 'OM', 'QA', //
  'SD', 'SY', //
};

/// The first day of the week in [localeName] (`en_US`, `en-US`,
/// `zh_Hant_TW`, `en_US.UTF-8`), as a [DateTime.weekday] value; Monday when it
/// names no region.
int firstWeekdayOfLocale(String localeName) {
  final withoutPosixSuffix = localeName.split(RegExp('[.@]')).first;
  final region = Locale.tryParse(withoutPosixSuffix)?.countryCode;
  if (_sundayRegions.contains(region)) return DateTime.sunday;
  if (_saturdayRegions.contains(region)) return DateTime.saturday;
  if (region == 'MV') return DateTime.friday;
  return DateTime.monday;
}
