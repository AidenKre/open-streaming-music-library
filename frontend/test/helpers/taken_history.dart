import 'dart:convert';

/// The events that a /history server took, as its two routes carry them.
class TakenHistory {
  final _events = <Object?, Map<String, Object?>>{};

  /// Takes every event of the [body] of a POST /history; returns the answer.
  Map<String, Object?> post(String body) {
    final events = eventsOf(body);
    final uuids = [for (final event in events) event['event_uuid']];
    keep(events, uuids);
    return {'acknowledged': uuids};
  }

  /// The events in the [body] of a POST /history.
  static List<Map<String, Object?>> eventsOf(String body) =>
      ((jsonDecode(body) as Map<String, Object?>)['events'] as List)
          .cast<Map<String, Object?>>();

  /// Takes those of the [events] that [acknowledged] names.
  void keep(List<Map<String, Object?>> events, List<Object?> acknowledged) {
    for (final event in events) {
      final uuid = event['event_uuid'];
      if (acknowledged.contains(uuid)) _events[uuid] = event;
    }
  }

  /// The answer to GET /history/changes: what comes after revision [after].
  Map<String, Object?> changes(int after) => {
    'events': [
      for (final (i, event) in _events.values.indexed)
        if (i >= after) {...event, 'revision': i + 1, 'received_at': 9},
    ],
    'nextCursor': null,
    'latestRevision': _events.length,
  };

  void clear() => _events.clear();
}
