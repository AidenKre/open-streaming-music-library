import 'dart:convert';

import 'package:http/http.dart' as http;

const healthyBody = '{"message":"Healthy"}';

http.Response healthyAnswer([int status = 200]) =>
    http.Response(healthyBody, status);

/// The error envelope for a token the server no longer accepts.
const invalidTokenBody =
    '{"detail":{"code":"invalid_token","message":"Sign in again."}}';

const _signUpOpenAuth = <String, Object?>{'version': 1, 'signup_enabled': true};

/// The body of `/app/info`. A null [instanceId] or [auth] leaves its block
/// out; [server] adds to the server's block.
Map<String, Object?> appInfoBody({
  required String? instanceId,
  Map<String, Object?>? auth = _signUpOpenAuth,
  Map<String, Object?> server = const {},
}) => {
  if (instanceId != null) 'server': {'instance_id': instanceId, ...server},
  'auth': ?auth,
};

http.Response appInfoAnswer({required String? instanceId}) =>
    http.Response(jsonEncode(appInfoBody(instanceId: instanceId)), 200);

/// A successful log-in or account creation. The tokens are `tok-` and `med-`
/// followed by [tokenName], the username when null.
http.Response signInAnswer({
  required int userId,
  required String username,
  required String instanceId,
  String? tokenName,
  int status = 200,
  Map<String, String> headers = const {},
}) => http.Response(
  jsonEncode({
    'token': 'tok-${tokenName ?? username}',
    'media_token': 'med-${tokenName ?? username}',
    'server_instance_id': instanceId,
    'user': {
      'id': userId,
      'username': username,
      'is_admin': false,
      'is_master_admin': false,
    },
  }),
  status,
  headers: headers,
);
