import 'package:frontend/api/lastfm_api.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/dto/lastfm_dtos.dart';
import 'package:frontend/models/lastfm_authorization_url.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/services/lastfm/lastfm_links.dart';

const _connectionId = 'c0ffee00-0000-4000-8000-000000000001';
final _authorizationUrl = LastfmAuthorizationUrl.tryParse(
  'https://www.last.fm/api/auth/'
  '?api_key=0123456789abcdef0123456789abcdef&token=made-up-token',
)!;

/// A server that keeps one Last.fm connection in memory and approves it at
/// once. Every value is made up.
class ScenarioLastfmApi implements LastfmApi {
  LastfmStatus _status = _withoutAccount(LastfmAccountState.notConnected);

  @override
  Stream<void> get verifiedAgain => const Stream<void>.empty();

  @override
  bool get isVerifiedNow => true;

  @override
  Future<LastfmStatus> status() async => _status;

  @override
  Future<LastfmAuthorization?> connect() async {
    _status = _withoutAccount(LastfmAccountState.awaitingAuthorization);
    return LastfmAuthorization(url: _authorizationUrl);
  }

  @override
  Future<LastfmCompleted?> complete() async {
    _status = _withAccount(LastfmAccountState.connectedDisabled);
    return LastfmCompleted(
      connectionId: _connectionId,
      accountName: SampleLibrary.lastfmAccount,
      state: _status.state,
    );
  }

  @override
  Future<void> enable(String connectionId) async =>
      _status = _withAccount(LastfmAccountState.enabled);

  @override
  Future<void> disconnect() async =>
      _status = _withoutAccount(LastfmAccountState.notConnected);

  @override
  Future<void> nowPlaying(String trackUuid) async {}
}

LastfmStatus _withoutAccount(LastfmAccountState state) => LastfmStatus(
  service: LastfmServerState.running,
  state: state,
  needsReconnect: false,
  counts: _noListens,
);

LastfmStatus _withAccount(LastfmAccountState state) => LastfmStatus(
  service: LastfmServerState.running,
  state: state,
  needsReconnect: false,
  accountName: SampleLibrary.lastfmAccount,
  connectionId: _connectionId,
  counts: _noListens,
);

const _noListens = LastfmCounts(
  pending: 0,
  sent: 0,
  ignored: 0,
  failed: 0,
  dropped: 0,
);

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
  Future<bool> open(LastfmLink link) async => true;
}
