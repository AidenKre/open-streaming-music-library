import 'dart:async';
import 'dart:convert';

import 'package:frontend/api/api_client.dart' show databaseBusyCode;
import 'package:http/http.dart' as http;

import 'edit_outbox_harness.dart';
import 'library_seed.dart';
import 'stamped_server.dart';

typedef ServerAnswer = (int, Object?);

/// One track as the server has it.
class ServerTrack {
  ServerTrack(this.seed)
    : fields = {
        'title': seed.title,
        'artist': seed.artist,
        'album': seed.album,
        'album_artist': seed.artist,
        'genre': null,
        'year': null,
      };

  final SeedTrack seed;
  final Map<String, Object?> fields;
  int revision = 1;
  String codec = 'flac';

  Map<String, Object?> toJson() => {
    'uuid_id': seed.uuid,
    'created_at': 1000,
    'last_updated': 1000,
    'revision': revision,
    'metadata': {
      ...fields,
      'artist_id': seed.artistId,
      'album_id': seed.albumId,
      'codec': codec,
      'duration': 60.0,
      'bitrate_kbps': 900.0,
      'sample_rate_hz': 44100,
      'channels': 2,
      'has_album_art': false,
    },
  };
}

/// The server's rules for metadata edits, over [outboxLibrary]: an edit builds
/// on the current revision or is a conflict, a batch names every track of its
/// target and is saved whole or not at all, and a batch id that was saved is
/// answered with its first result.
class EditServer {
  EditServer() {
    http
      ..stamp = null
      ..onPatchTrack = _patch
      ..onGetTrack = ((uuid) => switch (tracks[uuid]) {
        null => (404, {'detail': 'Track not found'}),
        final track => (200, track.toJson()),
      })
      ..onChanges = _changesAfter
      ..onBatchEdit = (body) {
        batches.add(body);
        ServerAnswer save() => _saveBatch(body);
        return _next.isEmpty ? save() : _next.removeAt(0)(save);
      }
      ..onBatchEditStatus = _statusOf;
    for (final seed in outboxLibrary) {
      tracks[seed.uuid] = ServerTrack(seed);
    }
  }

  final http = StampedServer();
  final tracks = <String, ServerTrack>{};
  final _deletions = <String, int>{};
  final _receipts = <String, (String, ServerAnswer)>{};
  int _latest = 1;

  /// Every batch request, in order.
  final batches = <Map<String, dynamic>>[];

  /// The batch ids that were saved, in order.
  Iterable<String> get saved => _receipts.keys;

  /// How often an edit was answered with a revision conflict.
  int conflicts = 0;

  /// What answers the next batch requests, each once and in this order; `save`
  /// does what the server does with a request when nothing is set.
  final _next =
      <FutureOr<ServerAnswer> Function(ServerAnswer Function() save)>[];

  /// A batch request is answered with [answer], and nothing is saved.
  void answerOnce(ServerAnswer answer) => _next.add((_) => answer);

  /// The answer to a batch request is lost, before or after the save.
  void loseAnswerOnce({required bool saved}) => _next.add((save) {
    if (saved) save();
    throw httpDown;
  });

  /// Holds the answer to a batch request until it is released. The batch is
  /// saved when it arrives with [savedFirst], else at the release.
  HeldAnswer holdOnce({bool savedFirst = false}) {
    final held = HeldAnswer._();
    _next.add((save) async {
      final early = savedFirst ? save() : null;
      held._arrived.complete();
      return await held._answer.future ?? early ?? save();
    });
    return held;
  }

  /// A batch request is accepted: the batch runs in the background.
  BackgroundBatch acceptOnce() {
    final running = BackgroundBatch._(this);
    _next.add((save) {
      final id = batches.last['batch_id'] as String;
      _background[id] = running.._save = save;
      return (202, {'batch_id': id});
    });
    return running;
  }

  final _background = <String, BackgroundBatch>{};

  /// How many files of a saved batch are still to be written, by its id: those
  /// of its first tracks when it is saved.
  final filesLeft = <String, int>{};

  /// What the next questions about a batch are answered with, each once and in
  /// this order, before its true state is.
  final statusAnswers = <ServerAnswer>[];

  /// The batch ids that were asked about, in order.
  Iterable<String> get asked => [
    for (final request in http.requestsMatching('GET /tracks/batch-edit/'))
      request.split('/').last,
  ];

  ServerAnswer _statusOf(String id) {
    if (statusAnswers.isNotEmpty) return statusAnswers.removeAt(0);
    if (_receipts[id] case (_, (_, final result))) {
      final tracks = ((result! as Map)['tracks'] as List).length;
      return (
        200,
        {
          'batch_id': id,
          'status': 'saved',
          'track_count': tracks,
          'tracks_prepared': tracks,
          'files_pending': filesLeft[id] ?? 0,
          'result': result,
        },
      );
    }
    return _background[id]?._standing(id) ?? batchNotFound;
  }

  /// Another device changed [uuid].
  void change(String uuid, Map<String, Object?> fields) => tracks[uuid]!
    ..fields.addAll(fields)
    ..revision = ++_latest;

  void add(SeedTrack seed) =>
      tracks[seed.uuid] = ServerTrack(seed)..revision = ++_latest;

  void delete(String uuid) {
    tracks.remove(uuid);
    _deletions[uuid] = ++_latest;
  }

  Map<String, Object?> valuesOf(String field) => {
    for (final track in tracks.values) track.seed.uuid: track.fields[field],
  };

  static const _notFields = {
    'batch_id',
    'album_id',
    'artist_id',
    'tracks',
    'write_mode',
    'base_revision',
  };

  Map<String, Object?> _fieldsOf(Map<String, dynamic> body) => {
    for (final MapEntry(:key, :value) in body.entries)
      if (!_notFields.contains(key)) key: value,
  };

  ServerAnswer _patch(String uuid, Map<String, dynamic> body) {
    final track = tracks[uuid];
    if (track == null) return (404, {'detail': 'Track not found'});
    if (track.revision != body['base_revision']) {
      conflicts++;
      return (
        409,
        {
          'detail': {
            'error': 'revision_conflict',
            'current_revision': track.revision,
          },
        },
      );
    }
    change(uuid, _fieldsOf(body));
    return (
      200,
      {'uuid_id': uuid, 'revision': track.revision, 'master_written': false},
    );
  }

  ServerAnswer _saveBatch(Map<String, dynamic> body) {
    final id = body['batch_id'] as String;
    final request = jsonEncode(body);
    if (_receipts[id] case (final first, final answer)) {
      return first == request ? answer : operationConflict;
    }
    final listed = {
      for (final track in (body['tracks'] as List).cast<Map<String, dynamic>>())
        track['uuid_id'] as String: track['base_revision'],
    };
    if (!listed.keys.every(tracks.containsKey)) {
      return (404, {'detail': 'Track not found'});
    }
    final target = [
      for (final track in tracks.values)
        if (track.seed.albumId == body['album_id'] ||
            track.seed.artistId == body['artist_id'])
          track.seed.uuid,
    ]..sort();
    final stale = [
      for (final uuid in {...target, ...listed.keys})
        if (listed[uuid] != tracks[uuid]!.revision) uuid,
    ];
    if (stale.isNotEmpty) {
      conflicts++;
      return (
        409,
        {
          'detail': {
            'error': 'revision_conflict',
            'conflicts': [
              for (final uuid in stale)
                {'uuid_id': uuid, 'current_revision': tracks[uuid]!.revision},
            ],
          },
        },
      );
    }
    for (final uuid in target) {
      change(uuid, _fieldsOf(body));
    }
    final answer = (
      200,
      {
        'batch_id': id,
        'tracks': [
          for (final (i, uuid) in target.indexed)
            {
              'uuid_id': uuid,
              'revision': tracks[uuid]!.revision,
              'master_written':
                  body['write_mode'] == 'db_and_master' &&
                  tracks[uuid]!.codec == 'flac' &&
                  i >= (filesLeft[id] ?? 0),
            },
        ],
      },
    );
    _receipts[id] = (request, answer);
    return answer;
  }

  Map<String, Object?> _changesAfter(int after) => {
    'changes': [
      for (final track in tracks.values)
        if (track.revision > after)
          {
            'type': 'upsert',
            'revision': track.revision,
            'uuid_id': track.seed.uuid,
            'track': track.toJson(),
          },
      for (final MapEntry(key: uuid, value: revision) in _deletions.entries)
        if (revision > after)
          {
            'type': 'delete',
            'revision': revision,
            'uuid_id': uuid,
            'track': null,
          },
    ]..sort((a, b) => (a['revision']! as int) - (b['revision']! as int)),
    'latestRevision': _latest,
    'nextCursor': null,
  };
}

/// A transport failure: nothing is known about the request.
final httpDown = http.ClientException('connection lost');

/// The answer to a batch request, given when the test says so.
class HeldAnswer {
  HeldAnswer._();

  final _arrived = Completer<void>();
  final _answer = Completer<ServerAnswer?>();

  /// The request has reached the server.
  Future<void> get arrived => _arrived.future;

  /// Saves the batch and answers, or answers [instead] without saving.
  void release([ServerAnswer? instead]) => _answer.complete(instead);
}

/// A batch the server runs in the background, as the test moves it on.
class BackgroundBatch {
  BackgroundBatch._(this._server);

  final EditServer _server;
  ServerAnswer Function()? _save;
  ServerAnswer? _refusal;
  int? _prepared;
  int _tracks = 1;

  /// It runs, and [tracks] [of] its tracks are ready to be saved.
  void prepare(int tracks, {required int of}) {
    _prepared = tracks;
    _tracks = of;
  }

  /// Saves it, with [filesLeft] files still to write.
  void save({int filesLeft = 0}) {
    final (status, result) = _save!();
    if (status == 200) {
      _isSaved = true;
      _server.filesLeft[(result! as Map)['batch_id'] as String] = filesLeft;
    } else {
      _refusal = (status, result);
    }
  }

  void refuse(ServerAnswer refusal) => _refusal = refusal;

  /// Refuses it with [refusal] or saves it, unless it has not arrived or is
  /// over.
  void endIfRunning(ServerAnswer? refusal) {
    if (_save == null || _refusal != null || _isSaved) return;
    refusal == null ? save() : refuse(refusal);
  }

  bool _isSaved = false;

  ServerAnswer _standing(String id) =>
      _refusal ??
      (
        200,
        {
          'batch_id': id,
          'status': _prepared == null ? 'waiting' : 'running',
          'track_count': _tracks,
          'tracks_prepared': _prepared ?? 0,
          'files_pending': null,
          'result': null,
        },
      );
}

/// An error of the server's own, as it sends one.
ServerAnswer refusal(
  int status,
  String code,
  String message, {
  required bool retryable,
}) => (
  status,
  {
    'detail': {'error': code, 'message': message, 'retryable': retryable},
  },
);

final serverBusy = refusal(
  503,
  'server_busy',
  'The server is busy. Nothing was changed.',
  retryable: true,
);

final trackPendingDeletion = refusal(
  409,
  'track_pending_deletion',
  'This track is being deleted.',
  retryable: true,
);

final operationConflict = refusal(
  409,
  'operation_conflict',
  'This operation ID was already used for a different request.',
  retryable: false,
);

final diskFull = refusal(
  507,
  'insufficient_storage',
  'Not enough space. Nothing was changed.',
  retryable: true,
);

final batchNotFound = refusal(
  404,
  'batch_edit_not_found',
  'Batch edit not found.',
  retryable: false,
);

final nameInUse = refusal(
  409,
  'name_in_use',
  'The name is taken.',
  retryable: false,
);

final databaseBusy = refusal(
  503,
  databaseBusyCode,
  'The server is busy. Try again in a moment.',
  retryable: true,
);
