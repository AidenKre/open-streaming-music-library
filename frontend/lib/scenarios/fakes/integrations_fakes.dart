import 'package:frontend/api/lastfm_api.dart';
import 'package:frontend/models/dto/lastfm_dtos.dart';
import 'package:frontend/models/lastfm_authorization_url.dart';
import 'package:frontend/services/lastfm/lastfm_links.dart';

const _account = 'listener_01';
const _connectionId = 'c0ffee00-0000-4000-8000-000000000001';
const _authorizationUrl =
    'https://www.last.fm/api/auth/'
    '?api_key=0123456789abcdef0123456789abcdef&token=made-up-token';

/// A server that keeps one Last.fm connection in memory and approves it at
/// once. Every value is made up.
class ScenarioLastfmApi implements LastfmApi {
  String _state = 'not_connected';

  @override
  Stream<void> get verifiedAgain => const Stream<void>.empty();

  @override
  bool get isVerifiedNow => true;

  @override
  Future<LastfmStatus> status() async {
    final connected = _state == 'connected_disabled' || _state == 'enabled';
    return LastfmStatus.fromJson({
      'service': 'running',
      'state': _state,
      'needs_reconnect': false,
      'account_name': connected ? _account : null,
      'connection_id': connected ? _connectionId : null,
      'counts': const {
        'pending': 0,
        'sent': 0,
        'ignored': 0,
        'failed': 0,
        'dropped': 0,
      },
    });
  }

  @override
  Future<LastfmAuthorization?> connect() async {
    _state = 'awaiting_authorization';
    return LastfmAuthorization.fromJson({
      'authorization_url': _authorizationUrl,
    });
  }

  @override
  Future<LastfmCompleted?> complete() async {
    _state = 'connected_disabled';
    return LastfmCompleted.fromJson({
      'connection_id': _connectionId,
      'account_name': _account,
      'state': _state,
    });
  }

  @override
  Future<void> enable(String connectionId) async => _state = 'enabled';

  @override
  Future<void> disconnect() async => _state = 'not_connected';

  @override
  Future<void> nowPlaying(String trackUuid) async {}
}

/// Says every link opened, and opens none.
class ScenarioLastfmLinks implements LastfmLinks {
  @override
  Future<bool> openCredit() async => true;

  @override
  Future<bool> openTerms() async => true;

  @override
  Future<bool> openPrivacy() async => true;

  @override
  Future<bool> openProfile(String accountName) async => true;

  @override
  Future<bool> openAuthorization(LastfmAuthorizationUrl url) async => true;

  @override
  Future<bool> openLink(Uri uri) async => true;
}
