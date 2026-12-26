import 'package:flutter/foundation.dart';
import 'package:frontend/models/app/value_equal.dart';

/// The history event kinds this app writes and reads, as stored and sent
/// (`history_events.kind`, the wire `kind`). Strings, not an enum: a kind
/// from a newer server stays a valid event.
abstract final class HistoryKind {
  /// A listen of a track.
  static const play = 'play';

  /// An accepted play request for a track, album or artist; not a listen.
  static const clicked = 'clicked';
}

/// Why an event is held back from upload (`history_sync_failures.reason`).
abstract final class HistoryFailureReason {
  /// The server answered 409: it holds another payload under the event id.
  static const conflict = 'conflict';

  /// The server refused the event (413 for a single event, or 422).
  static const rejected = 'rejected';

  /// The event alone is larger than an upload batch may be.
  static const oversized = 'oversized';
}

/// The immutable history event payload. `occurredAt` is Unix milliseconds
/// UTC; measures are seconds, null when unknown (never 0).
class HistoryEventPayload extends ValueEqual {
  const HistoryEventPayload({
    required this.eventUuid,
    required this.kind,
    required this.entityType,
    required this.entityRef,
    required this.occurredAt,
    this.secondsPlayed,
    this.trackLength,
  });

  final String eventUuid;
  final String kind;
  final String entityType;
  final String entityRef;
  final int occurredAt;
  final double? secondsPlayed;
  final double? trackLength;

  /// The wire object (snake_case keys, the POST /history event shape).
  Map<String, Object?> toJson() => {
    'event_uuid': eventUuid,
    'kind': kind,
    'entity_type': entityType,
    'entity_ref': entityRef,
    'occurred_at': occurredAt,
    'seconds_played': secondsPlayed,
    'track_length': trackLength,
  };

  /// The one strict reader of [toJson]'s shape, for the /history/changes
  /// transport and the listen drafts' stored payload: every key present;
  /// the strings and `occurred_at` (an int) of their exact types; a measure a
  /// number (read as a double) or null (unknown is not zero). Anything else
  /// is a [FormatException].
  factory HistoryEventPayload.fromJson(Object? json) {
    if (json is! Map) throw const FormatException('event is not an object');
    return HistoryEventPayload(
      eventUuid: _string(json, 'event_uuid'),
      kind: _string(json, 'kind'),
      entityType: _string(json, 'entity_type'),
      entityRef: _string(json, 'entity_ref'),
      occurredAt: _int(json, 'occurred_at'),
      secondsPlayed: _measure(json, 'seconds_played'),
      trackLength: _measure(json, 'track_length'),
    );
  }

  @override
  List<Object?> get fields => [
    eventUuid,
    kind,
    entityType,
    entityRef,
    occurredAt,
    secondsPlayed,
    trackLength,
  ];

  @override
  String toString() => 'HistoryEventPayload(${toJson()})';
}

void _require(Map<Object?, Object?> raw, String key) {
  if (!raw.containsKey(key)) throw FormatException('missing $key');
}

int _int(Map<Object?, Object?> raw, String key) {
  _require(raw, key);
  final v = raw[key];
  if (v is! int) throw FormatException('$key is not an int');
  return v;
}

String _string(Map<Object?, Object?> raw, String key) {
  _require(raw, key);
  final v = raw[key];
  if (v is! String) throw FormatException('$key is not a string');
  return v;
}

/// A measure: a number (as double) or null; unknown is not zero.
double? _measure(Map<Object?, Object?> raw, String key) {
  _require(raw, key);
  final v = raw[key];
  if (v == null) return null;
  if (v is! num) throw FormatException('$key is not a number or null');
  return v.toDouble();
}

/// An event as the server returns it from GET /history/changes.
@immutable
class HistoryServerEvent {
  const HistoryServerEvent({
    required this.payload,
    required this.revision,
    required this.receivedAt,
  });

  /// A GET /history/changes event: the payload ([HistoryEventPayload.fromJson])
  /// plus the integer `revision` and `received_at`. Anything else is a
  /// [FormatException].
  factory HistoryServerEvent.fromJson(Object? json) {
    final payload = HistoryEventPayload.fromJson(json);
    final map = json as Map;
    return HistoryServerEvent(
      payload: payload,
      revision: _int(map, 'revision'),
      receivedAt: _int(map, 'received_at'),
    );
  }

  final HistoryEventPayload payload;
  final int revision;
  final int receivedAt;
}

/// One GET /history/changes page.
@immutable
class HistoryPage {
  const HistoryPage({
    required this.events,
    required this.nextCursor,
    required this.latestRevision,
    this.startMark,
    this.isRestored = false,
    this.servedBy,
  });

  final List<HistoryServerEvent> events;
  final int? nextCursor;
  final int latestRevision;

  /// The mark of the server's current run; null when the answer carried none.
  final String? startMark;

  /// The server does not know the mark it was sent: it was restored from an
  /// older copy, and the page holds nothing.
  final bool isRestored;

  /// The server instance that served this page; null when the response
  /// carried no stamp.
  final String? servedBy;
}

/// The events of one POST /history.
class HistoryUploadBatch {
  HistoryUploadBatch(List<HistoryEventPayload> events)
    : events = List.unmodifiable(events);
  final List<HistoryEventPayload> events;
  List<String> get eventUuids => [for (final e in events) e.eventUuid];

  /// The request body.
  Map<String, Object?> toJson() => {
    'events': [for (final event in events) event.toJson()],
  };
}
