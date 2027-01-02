/// [one] when [n] is 1, else "[n] [many]": `countText(1, '1 event held
/// back', 'events held back')` reads "1 event held back", with 3 "3 events
/// held back".
String countText(int n, String one, String many) =>
    n == 1 ? one : '${formatCount(n)} $many';

/// [n] with one comma per three digits: 5012 reads "5,012".
String formatCount(int n) {
  final digits = n.abs().toString();
  final out = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) out.write(',');
    out.write(digits[i]);
  }
  return out.toString();
}

/// The full plays of something that was listened to: '41 plays'. Null for
/// none, of which nothing is said.
String? playCountText(int plays) =>
    plays == 0 ? null : countText(plays, '1 play', 'plays');
