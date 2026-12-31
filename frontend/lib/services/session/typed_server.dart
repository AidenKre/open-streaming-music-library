part of '../session_service.dart';

/// Asks the server at [typed] for its public information. Null when the
/// address rule refuses [typed], which is then not asked. Nothing is saved.
Future<ServerAnswer?> _askServer(Ref ref, String typed) =>
    throw UnimplementedError();
