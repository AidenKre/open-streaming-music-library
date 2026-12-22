// The pages under lib/ui/ observe the model's state and send input to their
// controller, and a controller leaves I/O to the model. The layering rules
// judge what these files import; this test looks at the providers and classes
// they name.
import 'package:flutter_test/flutter_test.dart';

import '../helpers/lib_sources.dart';
import 'layering_rules.dart';

/// The files of lib/, by their path in it.
final _files = appSources.files.keys;
final _views = oldViewFiles(appSources);

String _source(String path) => libSources()[path]!;

void main() {
  _boundaryTests();

  test('views do not drive the sync or conversion-job notifiers', () {
    const forbidden = [
      'trackSyncProvider.notifier',
      'conversionJobsProvider.notifier',
    ];
    _expectNamedThingsExist(forbidden);
    final offenders = [
      for (final file in _files.where((path) => path.startsWith('ui/')))
        for (final pattern in forbidden)
          if (_source(file).contains(pattern)) '$file: $pattern',
    ];
    expect(offenders, isEmpty);
  });

  test('the session controller does no I/O of its own', () {
    final source = _source('ui/session_controller.dart');
    const names = [
      'AuthApi(',
      'credentialStoreProvider',
      'sharedPreferencesProvider',
      'apiClientProvider',
      'serverBindingRepositoryProvider',
    ];
    _expectNamedThingsExist(names);
    for (final forbidden in names) {
      expect(source.contains(forbidden), isFalse, reason: forbidden);
    }
  });
}

/// The things a "never names X" check lists still exist in lib/ (a renamed
/// one would let the check pass without checking anything): a provider is
/// still declared, `Type(` and `Type.member` still name a class (and its
/// member).
void _expectNamedThingsExist(List<String> patterns) {
  final sources = [for (final path in _files) _source(path)];
  for (final pattern in patterns) {
    final name = pattern.replaceAll(RegExp(r'(\.notifier|\()$'), '');
    if (name.endsWith('Provider')) {
      expect(_declaredInLib(name), isTrue, reason: pattern);
      continue;
    }
    final parts = name.split('.');
    final type = RegExp('\\bclass ${parts.first}\\b');
    final member = parts.length > 1 ? RegExp('\\b${parts[1]}\\(') : null;
    expect(
      sources.any(
        (s) => type.hasMatch(s) && (member == null || member.hasMatch(s)),
      ),
      isTrue,
      reason: pattern,
    );
  }
}

/// Whether a top-level `final` or `const` named [name] is declared in lib/.
bool _declaredInLib(String name) {
  final declaration = RegExp(
    '^(?:final|const)\\b[^=;]*\\b$name\\s*=',
    multiLine: true,
  );
  return _files.any((path) => declaration.hasMatch(_source(path)));
}

/// The model's command side: its services, I/O providers and the scope's
/// rebuild hook. A view never names them.
const _modelCommandProviders = [
  'databaseProvider',
  'apiClientProvider',
  'unauthenticatedApiClientProvider',
  'credentialsProvider',
  'credentialStoreProvider',
  'sharedPreferencesProvider',
  'sessionServiceProvider',
  'localResetServiceProvider',
  'onSessionChangedProvider',
  'serverBindingRepositoryProvider',
  'serverBindingGateProvider',
];

void _boundaryTests() {
  // A renamed provider would silently void the check that names it.
  test('every provider the checks name still exists', () {
    final missing = [
      for (final name in _modelCommandProviders)
        if (!_declaredInLib(name)) name,
    ];
    expect(missing, isEmpty);
  });

  test('every view is found, and the controllers are not views', () {
    expect(_views, containsAll(['ui/startup_gate.dart', 'ui/login_page.dart']));
    expect(_views, isNot(contains('ui/session_controller.dart')));
    expect(_views, isNot(contains('ui/library_actions.dart')));
  });

  test('no view names a model-command provider or the rebuild hook', () {
    final offenders = [
      for (final file in _views)
        for (final name in _modelCommandProviders)
          if (RegExp('\\b$name\\b').hasMatch(_source(file))) '$file: $name',
    ];
    expect(offenders, isEmpty);
  });

  test('the uploads views name no provider of the uploads model', () {
    final views = _views.where((path) => path.startsWith('ui/uploads/'));
    expect(views, contains('ui/uploads/uploads_page.dart'));
    const modelProviders = [
      'uploadManagerProvider',
      'uploadsApiProvider',
      'uploadSourcePickerProvider',
      'uploadsVisibilityProvider',
      'uploadBatchIntentsProvider',
      'uploadReviewIntentsProvider',
      'uploadStateCountsProvider',
      'uploadIntentStoreProvider',
      'uploadZipChildrenProvider',
      'uploadsOverviewProvider',
      'uploadOtherDeviceSendingProvider',
    ];
    for (final name in modelProviders) {
      expect(_declaredInLib(name), isTrue, reason: name);
    }
    final offenders = [
      for (final file in views)
        for (final name in modelProviders)
          if (RegExp('\\b$name\\b').hasMatch(_source(file))) '$file: $name',
    ];
    expect(offenders, isEmpty);
  });

  test('the uploads controller does no I/O of its own', () {
    final source = _source('ui/uploads/uploads_controller.dart');
    const names = [
      'uploadsApiProvider',
      'apiClientProvider',
      'databaseProvider',
      'uploadIntentStoreProvider',
      'FileUploadSource.open',
    ];
    _expectNamedThingsExist(names);
    for (final forbidden in names) {
      expect(source.contains(forbidden), isFalse, reason: forbidden);
    }
  });

  // The review controller reaches the model only through the review model, the
  // preview controller and observed providers.
  test('the review controller does no I/O of its own', () {
    final source = _source('ui/uploads/upload_review_controller.dart');
    const names = [
      'uploadsApiProvider',
      'apiClientProvider',
      'databaseProvider',
      'uploadIntentStoreProvider',
      'uploadManagerProvider',
      'browseRepositoryProvider',
      'trackSyncProvider',
      'editOutboxProvider',
    ];
    _expectNamedThingsExist(names);
    for (final forbidden in names) {
      expect(source.contains(forbidden), isFalse, reason: forbidden);
    }
    expect(_views, contains('ui/uploads/upload_review_page.dart'));
  });

  // There is no process-wide client; only scope-bound clients exist.
  test('no code uses ApiClient.instance or ApiClient.init', () {
    final offenders = [
      for (final file in _files)
        if (RegExp(
          r'ApiClient\s*\.\s*(instance|init)\b',
        ).hasMatch(_source(file)))
          file,
    ];
    expect(offenders, isEmpty);
  });
}
