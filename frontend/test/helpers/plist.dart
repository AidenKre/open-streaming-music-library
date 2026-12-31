/// Reads an XML property list made of dicts, arrays, strings and booleans.
Object? parsePlist(String xml) {
  final tokens = RegExp(r'<[^?!][^>]*>|[^<]+')
      .allMatches(xml)
      .map((m) => m.group(0)!)
      .where((t) => t.trim().isNotEmpty)
      .toList();
  var next = 0;

  String text(String closing) {
    if (tokens[next] == closing) {
      next++;
      return '';
    }
    final value = tokens[next];
    next += 2;
    return value;
  }

  Object? value() {
    final tag = tokens[next++];
    switch (tag) {
      case '<true/>':
        return true;
      case '<false/>':
        return false;
      case '<array/>':
        return <Object?>[];
      case '<string>':
        return text('</string>');
      case '<array>':
        final list = <Object?>[];
        while (tokens[next] != '</array>') {
          list.add(value());
        }
        next++;
        return list;
      case '<dict>':
        final map = <String, Object?>{};
        while (tokens[next] != '</dict>') {
          next++;
          final key = text('</key>');
          if (map.containsKey(key)) {
            throw FormatException('duplicate plist key: $key');
          }
          map[key] = value();
        }
        next++;
        return map;
      default:
        throw FormatException('unexpected plist tag: $tag');
    }
  }

  while (!tokens[next].startsWith('<plist')) {
    next++;
  }
  next++;
  return value();
}
