const httpsRequiredMessage =
    'Use an https:// address. http:// works only for a server on this '
    'computer.';

const _thisComputer = {'localhost', '127.0.0.1', '::1'};

/// The addresses a person can mean by [typed], in the order to ask them.
/// Empty when it is no address at all.
List<String> addressesToAsk(String typed) {
  final text = typed.trim();
  final candidates = text.contains('://')
      ? [text]
      : ['https://$text', 'http://$text'];
  return [
    for (final candidate in candidates)
      if (Uri.tryParse(candidate) case final uri? when uri.host.isNotEmpty)
        serverAddressOf(uri),
  ];
}

/// Whether [typed] names a server in full and is not the beginning of an
/// address: a host with a dot inside it, an IPv6 host, this computer, or a
/// port.
bool isCompleteAddress(String typed) => addressesToAsk(typed).any((address) {
  final uri = Uri.parse(address);
  final host = uri.host;
  return uri.hasPort ||
      // Only an IPv6 host stands in brackets.
      uri.authority.contains('[') ||
      _thisComputer.contains(host) ||
      host.contains('.') && !host.endsWith('.');
});

/// Whether [address], one of [addressesToAsk], may be used. With
/// [requiresHttps], plain http is only for this computer.
bool mayUseAddress(String address, {required bool requiresHttps}) {
  final uri = Uri.parse(address);
  return !requiresHttps ||
      !uri.isScheme('http') ||
      _thisComputer.contains(uri.host);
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
