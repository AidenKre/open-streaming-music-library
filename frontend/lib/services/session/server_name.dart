/// What a person knows the server at [address] by: its host, with the port when
/// the address has one of its own. Null for an address without a host.
String? serverNameOf(String address) {
  final uri = Uri.tryParse(address);
  if (uri == null || uri.host.isEmpty) return null;
  return uri.replace(userInfo: '').authority;
}
