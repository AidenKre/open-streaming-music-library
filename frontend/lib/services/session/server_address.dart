/// The addresses a person can mean by [typed], in the order to ask them.
/// Empty when it is no address at all.
List<String> addressesToAsk(String typed) {
  final text = typed.trim();
  final candidates = text.contains('://')
      ? [text]
      : ['https://$text', 'http://$text'];
  return [
    for (final candidate in candidates)
      if (Uri.tryParse(candidate) case final uri?) serverAddressOf(uri),
  ];
}

/// The one form in which a server's address is kept: no slash at the end, no
/// query.
String serverAddressOf(Uri uri) => Uri(
  scheme: uri.scheme,
  userInfo: uri.userInfo,
  host: uri.host,
  port: uri.port,
  pathSegments: uri.pathSegments.where((segment) => segment.isNotEmpty),
).toString();
