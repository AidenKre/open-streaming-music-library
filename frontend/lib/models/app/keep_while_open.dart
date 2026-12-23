import 'package:frontend/models/app/destination.dart';
import 'package:riverpod/riverpod.dart';

/// Keeps the auto-disposed provider of [ref] alive for as long as [destination]
/// is open on some tab, also while nothing listens to it. While it is open on
/// none, the provider ends with its last listener. Called in every `build`.
void keepWhileOpen(Ref ref, Destination destination) =>
    throw UnimplementedError();
