/// Which server address may be used, and in what form it is used and saved.
library;

const httpsRequiredMessage =
    'Use an https:// address. http:// works only for a server on this '
    'computer.';

const _thisComputer = {'localhost', '127.0.0.1', '::1'};

/// [typed] without surrounding spaces and closing slashes, with `https://`
/// when it names no scheme. Null when [requiresHttps] and it is plain http to
/// another computer.
String? cleanServerAddress(String typed, {required bool requiresHttps}) {
  final trimmed = typed.trim();
  final full = trimmed.contains('://') ? trimmed : 'https://$trimmed';
  final rest = full.indexOf('://') + 3;
  final url =
      full.substring(0, rest) +
      full.substring(rest).replaceFirst(RegExp(r'/+$'), '');
  if (requiresHttps &&
      url.toLowerCase().startsWith('http://') &&
      !_thisComputer.contains(Uri.tryParse(url)?.host)) {
    return null;
  }
  return url;
}
