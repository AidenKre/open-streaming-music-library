import 'dart:async';
import 'dart:convert';

import 'package:frontend/api/api_client.dart' show databaseBusyCode;
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/tag_match_key.dart';
import 'package:http/http.dart' as http;

import 'edit_outbox_harness.dart';
import 'library_seed.dart';
import 'server_binding.dart' show testInstanceId;
import 'stamped_server.dart';

const _newArtistName = 'new_artist_name';
const _expectedMerge = 'expected_merge_artist_id';

typedef ServerAnswer = (int, Object?);

/// What tells one album from others; singles have no name, but a year.
typedef _Place = ({String? artist, String? album, Object? singlesOf});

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
        'date': null,
      },
      artistId = seed.artistId,
      albumId = seed.albumId!;

  final SeedTrack seed;
  final Map<String, Object?> fields;
  int artistId;
  int albumId;
  int revision = 1;
  String codec = 'flac';

  _Place get _place {
    final album = (fields['album'] as String?)?.toLowerCase();
    return (
      artist: tagMatchKey(
        (fields['album_artist'] ?? fields['artist']) as String?,
      ),
      album: album,
      singlesOf: album == null ? fields['year'] : null,
    );
  }

  Map<String, Object?> toJson() => {
    'uuid_id': seed.uuid,
    'created_at': 1000,
    'last_updated': 1000,
    'revision': revision,
    'metadata': {
      'track_number': seed.trackNumber,
      'disc_number': seed.discNumber,
      ...fields,
      'artist_id': artistId,
      'album_id': albumId,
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
/// target and no other, and is saved whole or not at all, and a batch id that
/// was saved is answered with its first result. A track is listed under the
/// artist and album its tags name. A merge of two artists that the request does
/// not expect is refused, and one it expects gives no album another name here.
/// An edit of the year alone makes it the date, and one of the date sets the
/// year.
class EditServer {
  EditServer() {
    http
      ..stamp = testInstanceId
      ..onPatchTrack = ((uuid, body) {
        patched.add((uuid, body['base_revision']));
        return patches._answer(() => _patch(uuid, body));
      })
      ..onGetTrack = ((uuid) => switch (tracks[uuid]) {
        null => (404, {'detail': 'Track not found'}),
        final track => (200, track.toJson()),
      })
      ..onChanges = _changesAfter
      ..onBatchEdit = (body) {
        batches.add(body);
        return _batchAnswers._answer(() => _saveBatch(body));
      }
      ..onBatchEditStatus = _statusOf;
    for (final seed in outboxLibrary) {
      tracks[seed.uuid] = ServerTrack(seed);
    }
  }

  final http = StampedServer();
  final tracks = <String, ServerTrack>{};

  /// The tracks whose file, where an edit is to change it, is written later.
  final writtenLater = <String>{};
  final _deletions = <String, int>{};
  final _receipts = <String, (String, ServerAnswer)>{};
  int _latest = 1;

  /// Every batch request, in order.
  final batches = <Map<String, dynamic>>[];

  /// The batch ids that were saved, in order.
  Iterable<String> get saved => _receipts.keys;

  /// The saved batches that merged their artist into another one, in order.
  final merges = <({String id, int into})>[];

  /// How often an edit was answered with a revision conflict.
  int conflicts = 0;

  /// Every request to edit one track, in order: the track and the revision the
  /// edit builds on.
  final patched = <(String, Object?)>[];

  /// What answers the next requests to edit one track.
  final patches = ScriptedAnswers._(attempts: 3);

  final _batchAnswers = ScriptedAnswers._(attempts: 1);

  /// A batch request is answered with [answer], and nothing is saved.
  void answerOnce(ServerAnswer answer) => _batchAnswers.answerOnce(answer);

  /// The answer to a batch request is lost, before or after the save.
  void loseAnswerOnce({required bool saved}) =>
      _batchAnswers.loseAnswerOnce(saved: saved);

  /// [ScriptedAnswers.holdOnce] for a batch request.
  HeldAnswer holdOnce({bool savedFirst = false}) =>
      _batchAnswers.holdOnce(savedFirst: savedFirst);

  /// A batch request is accepted: the batch runs in the background.
  BackgroundBatch acceptOnce() {
    final running = BackgroundBatch._(this);
    _batchAnswers._next.add((save) {
      final id = batches.last['batch_id'] as String;
      _background[id] = running
        .._id = id
        .._save = save;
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
          'result': {
            ...result as Map<String, Object?>,
            'files_pending': filesLeft[id] ?? 0,
          },
        },
      );
    }
    return _background[id]?._standing(id) ?? batchNotFound;
  }

  /// Another device changed [uuid].
  void change(String uuid, Map<String, Object?> fields) =>
      _edit({uuid: fields});

  /// Another device converts [uuid]: a new version with the same tags.
  void convert(String uuid) => tracks[uuid]!
    ..codec = 'mp3'
    ..revision = ++_latest;

  int _newId = 100;

  /// Gives each track its fields. An album whose tracks all go to another
  /// artist or name that no album has yet keeps its id, and so does
  /// [renamedArtist].
  void _edit(Map<String, Map<String, Object?>> edits, {int? renamedArtist}) {
    final placeBefore = <ServerTrack, _Place>{};
    for (final MapEntry(key: uuid, value: fields) in edits.entries) {
      final track = tracks[uuid]!;
      final before = track._place;
      track
        ..fields.addAll(withYearAndDate(fields))
        ..revision = ++_latest;
      if (track._place != before) placeBefore[track] = before;
    }
    while (placeBefore.isNotEmpty) {
      final MapEntry(key: first, value: before) = placeBefore.entries.first;
      final place = first._place;
      final album = [
        for (final track in tracks.values)
          if (track.albumId == first.albumId) track,
      ];
      final isWhole =
          (before.artist, before.album) != (place.artist, place.album) &&
          album.every((t) => placeBefore.containsKey(t) && t._place == place);
      final listed = [
        for (final track in tracks.values)
          if (!placeBefore.containsKey(track)) track,
      ];
      final sameArtist = listed.where((t) => t._place.artist == place.artist);
      final sameAlbum = listed.where((t) => t._place == place);
      final artistId =
          sameArtist.firstOrNull?.artistId ?? renamedArtist ?? _newId++;
      final albumId =
          sameAlbum.firstOrNull?.albumId ??
          (isWhole ? first.albumId : _newId++);
      for (final track in isWhole ? album : [first]) {
        track
          ..artistId = artistId
          ..albumId = albumId;
        placeBefore.remove(track);
      }
    }
  }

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
    final isWritten =
        body['write_mode'] == 'db_and_master' && track.codec == 'flac';
    final isLate = writtenLater.contains(uuid);
    return (
      200,
      {
        'uuid_id': uuid,
        'revision': track.revision,
        'master_written': isWritten && !isLate,
        'master_pending': isWritten && isLate,
      },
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
    final target = _targetOf(body);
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
    if (target.isEmpty) return (404, {'detail': 'Album or artist not found'});
    if (!target.containsAll(listed.keys)) return _notUnderTarget;
    if (_unexpectedMerge(body) case final refusal?) return refusal;
    final newName = body[_newArtistName];
    final namesBefore = _albumNames();
    _edit({
      for (final uuid in target)
        uuid: newName == null
            ? _fieldsOf(body)
            : {
                for (final tag in _tagsNaming(body['artist_id'], tracks[uuid]!))
                  tag: newName,
              },
    }, renamedArtist: newName == null ? null : body['artist_id'] as int);
    final answer = (
      200,
      {
        'batch_id': id,
        'changed_count': target.length,
        'files_pending': filesLeft[id] ?? 0,
        'renamed_albums': [
          for (final MapEntry(key: album, value: name) in _albumNames().entries)
            if (namesBefore[album] case final old? when name != old)
              {'album_id': album, 'old_name': old, 'new_name': name},
        ],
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

  /// The name of each album by its id; singles have none.
  Map<int, String> _albumNames() => {
    for (final track in tracks.values)
      track.albumId: ?track.fields['album'] as String?,
  };

  static const _notUnderTarget = (
    422,
    {'detail': 'A listed track is not under the edited album or artist'},
  );

  /// The tracks the batch [body] is about, in the order of their ids.
  Set<String> _targetOf(Map<String, dynamic> body) => {
    for (final uuid in tracks.keys.toList()..sort())
      if (body.containsKey(_newArtistName)
          ? _tagsNaming(body['artist_id'], tracks[uuid]!).isNotEmpty
          : tracks[uuid]!.albumId == body['album_id'] ||
                tracks[uuid]!.artistId == body['artist_id'])
        uuid,
  };

  /// The refusal of a rename to the name of another artist than the one the
  /// request expects.
  ServerAnswer? _unexpectedMerge(Map<String, dynamic> body) {
    final name = tagMatchKey(body[_newArtistName] as String?);
    if (name == null) return null;
    final other = tracks.values
        .where(
          (t) => t.artistId != body['artist_id'] && t._place.artist == name,
        )
        .firstOrNull;
    if (other == null) return null;
    if (other.artistId == body[_expectedMerge]) {
      merges.add((id: body['batch_id'] as String, into: other.artistId));
      return null;
    }
    return (
      409,
      {
        'detail': {
          'error': 'unexpected_artist_merge',
          'message': 'Not expected. Nothing was changed.',
          'retryable': false,
          'artist_id': other.artistId,
          'artist_name': other.fields['album_artist'] ?? other.fields['artist'],
        },
      },
    );
  }

  /// The tags of [track] that have the name of the artist [artistId].
  Iterable<String> _tagsNaming(Object? artistId, ServerTrack track) {
    final key = tracks.values
        .where((other) => other.artistId == artistId)
        .firstOrNull
        ?._place
        .artist;
    return ['artist', 'album_artist'].where(
      (tag) => key != null && tagMatchKey(track.fields[tag] as String?) == key,
    );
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

/// What answers the next requests of one kind, each once and in this order;
/// with nothing set, a request is saved. The app makes up to [attempts] of one
/// request before it gives up.
class ScriptedAnswers {
  ScriptedAnswers._({required this.attempts});

  final int attempts;

  /// `save` does what the server does with a request when nothing is set.
  final _next =
      <FutureOr<ServerAnswer> Function(ServerAnswer Function() save)>[];

  FutureOr<ServerAnswer> _answer(ServerAnswer Function() save) =>
      _next.isEmpty ? save() : _next.removeAt(0)(save);

  /// A request is answered with [answer], also when the app tries it again, and
  /// nothing is saved.
  void answerOnce(ServerAnswer answer) {
    for (var i = 0; i < (answer.$1 == 503 ? attempts : 1); i++) {
      _next.add((_) => answer);
    }
  }

  /// The connection fails for every attempt of a request, the first time before
  /// or after the save.
  void loseAnswerOnce({required bool saved}) {
    for (var i = 0; i < attempts; i++) {
      _next.add((save) {
        if (saved && i == 0) save();
        throw httpDown;
      });
    }
  }

  /// Holds the answer to a request until it is released. The edit is saved when
  /// it arrives with [savedFirst], else at the release.
  HeldAnswer holdOnce({bool savedFirst = false}) {
    final held = HeldAnswer._();
    _next.add((save) async {
      final early = savedFirst ? save() : null;
      held._arrived.complete();
      return await held._answer.future ?? early ?? save();
    });
    return held;
  }
}

/// The answer to a request, given when the test says so.
class HeldAnswer {
  HeldAnswer._();

  final _arrived = Completer<void>();
  final _answer = Completer<ServerAnswer?>();

  /// The request has reached the server.
  Future<void> get arrived => _arrived.future;

  /// Saves the edit and answers, or answers [instead] without saving.
  void release([ServerAnswer? instead]) => _answer.complete(instead);
}

/// A batch the server runs in the background, as the test moves it on.
class BackgroundBatch {
  BackgroundBatch._(this._server);

  final EditServer _server;
  late final String _id;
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
    // The result says which files are written.
    _server.filesLeft[_id] = filesLeft;
    final (status, result) = _save!();
    if (status == 200) {
      _isSaved = true;
    } else {
      _server.filesLeft.remove(_id);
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

  ServerAnswer _standing(String id) => (
    200,
    switch (_refusal) {
      (final status, final body) => {
        'batch_id': id,
        'status': 'refused',
        'status_code': status,
        'detail': (body! as Map)['detail'],
      },
      null => {
        'batch_id': id,
        'status': _prepared == null ? 'waiting' : 'running',
        'track_count': _tracks,
        'tracks_prepared': _prepared ?? 0,
        'result': null,
      },
    },
  );
}

/// An error of the server's own, as it sends one.
ServerAnswer refusal(
  int status,
  String code,
  String message, {
  required bool retryable,
  int? retryAfterSeconds,
}) => (
  status,
  {
    'detail': {
      'error': code,
      'message': message,
      'retryable': retryable,
      'retry_after_s': ?retryAfterSeconds,
    },
  },
);

final serverBusy = refusal(
  503,
  'server_busy',
  'The server is busy. Nothing was changed.',
  retryable: true,
);

/// A busy server that says how long to wait.
ServerAnswer busyFor(int seconds) => refusal(
  503,
  'server_busy',
  'The server is busy. Nothing was changed.',
  retryable: true,
  retryAfterSeconds: seconds,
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

/// Every route of the person's library answers with it before it looks at the
/// request, and a batch can end because of it.
final folderUnusable = refusal(
  503,
  'library_folder_unusable',
  'The library folder cannot be used.',
  retryable: false,
);

final fileUnreadable = refusal(
  500,
  'track_file_unreadable',
  'The server may not read a file.',
  retryable: false,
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
