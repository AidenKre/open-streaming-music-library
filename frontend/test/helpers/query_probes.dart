// Shared database probes for tests: they sit at the point where drift hands a
// statement to SQLite (a QueryInterceptor) and either pause it, record it,
// count the rows it returns or refuse it for its variables. A test that needs a
// different behaviour (a call log of a repository) keeps its own probe.
import 'dart:async';

import 'package:drift/drift.dart';

/// Pauses the [armAt]-th SELECT that reaches SQLite until [release].
///
/// Every SELECT that passes [where] (all of them by default) is counted in
/// [selects] before it is forwarded, in the order the database receives
/// them; the armed one announces itself through [reached] and waits for
/// [release] before it is forwarded, so [reached] always completes before
/// the statement runs. Statements and arguments reach SQLite unchanged.
class GatedSelects extends QueryInterceptor {
  GatedSelects({this.where});

  /// Which statements are counted and can be paused (all when null).
  final bool Function(String sql)? where;

  /// The number of counted SELECTs that have reached SQLite so far.
  int selects = 0;
  int? _at;
  final _reached = Completer<void>();
  final _release = Completer<void>();

  /// Completes when the armed SELECT has arrived and is paused.
  Future<void> get reached => _reached.future;

  /// Pauses the SELECT whose count is [absoluteNth] (compare [selects]).
  void armAt(int absoluteNth) => _at = absoluteNth;

  /// Lets the paused SELECT (and every later one) through; safe to repeat.
  void release() {
    if (!_release.isCompleted) _release.complete();
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (where == null || where!(statement)) {
      selects++;
      if (selects == _at) {
        if (!_reached.isCompleted) _reached.complete();
        await _release.future;
      }
    }
    return super.runSelect(executor, statement, args);
  }
}

/// One SELECT as the database received it.
typedef RecordedSelect = ({String sql, List<Object?> args});

/// The steps of a query plan in their order, each with the texts of the steps
/// it is part of, outermost first.
typedef PlanStep = ({String detail, List<String> within});

extension QueryPlans on GeneratedDatabase {
  /// SQLite's plan for [statement].
  Future<List<PlanStep>> planOf(RecordedSelect statement) async {
    final rows = await customSelect(
      'EXPLAIN QUERY PLAN ${statement.sql}',
      variables: [for (final arg in statement.args) Variable(arg)],
    ).get();
    final steps = <int, PlanStep>{};
    for (final row in rows) {
      final parent = steps[row.read<int>('parent')];
      steps[row.read<int>('id')] = (
        detail: row.read<String>('detail'),
        within: [...?parent?.within, ?parent?.detail],
      );
    }
    return [...steps.values];
  }
}

/// Counts the SELECTs that reach SQLite and, when asked, keeps each one's
/// statement and arguments in the order they arrived.
class SelectRecorder extends QueryInterceptor {
  SelectRecorder({this.capture = false});

  /// Whether [statements] is filled (the count is always kept).
  final bool capture;

  /// The number of SELECTs seen.
  int selects = 0;

  /// The statements seen, in order; empty unless [capture] is set.
  final List<RecordedSelect> statements = [];

  /// How many of the SELECTs seen pass [test]; needs [capture].
  int countMatching(bool Function(String sql) test) {
    assert(capture, 'countMatching reads the captured statements');
    return statements.where((s) => test(s.sql)).length;
  }

  /// Forgets everything seen so far.
  void reset() {
    selects = 0;
    statements.clear();
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    selects++;
    if (capture) {
      statements.add((sql: statement, args: List<Object?>.of(args)));
    }
    return super.runSelect(executor, statement, args);
  }
}

/// Adds up the rows SQLite returns for the SELECTs that pass [where] (all
/// of them by default) while [counting], and keeps each one's text.
class RowCounter extends QueryInterceptor {
  RowCounter({this.where});

  /// Which statements are counted (all when null).
  final bool Function(String sql)? where;

  bool counting = false;
  int rows = 0;

  /// The SELECTs received while [counting], in order.
  final statements = <String>[];

  /// Forgets everything seen so far; [counting] is left as it is.
  void reset() {
    rows = 0;
    statements.clear();
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final counted = where == null || where!(statement);
    if (counting && counted) statements.add(statement);
    final result = await super.runSelect(executor, statement, args);
    if (counting && counted) rows += result.length;
    return result;
  }
}

/// Counts the statements without a result set that pass [where].
class CustomStatementCounter extends QueryInterceptor {
  CustomStatementCounter({required this.where});

  final bool Function(String sql) where;

  int count = 0;

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (where(statement)) count++;
    return super.runCustom(executor, statement, args);
  }
}

/// Keeps the text of every statement SQLite runs, of any kind. A batch runs one
/// for each row it is given.
class StatementLog extends QueryInterceptor {
  final statements = <String>[];

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    statements.add(statement);
    return super.runSelect(executor, statement, args);
  }

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    statements.add(statement);
    return super.runInsert(executor, statement, args);
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    statements.add(statement);
    return super.runUpdate(executor, statement, args);
  }

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    statements.add(statement);
    return super.runDelete(executor, statement, args);
  }

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    statements.add(statement);
    return super.runCustom(executor, statement, args);
  }

  @override
  Future<void> runBatched(
    QueryExecutor executor,
    BatchedStatements statements,
  ) {
    for (final run in statements.arguments) {
      this.statements.add(statements.statements[run.statementIndex]);
    }
    return super.runBatched(executor, statements);
  }
}

/// Counts how often SQLite runs an INSERT. A batch runs one for each row it is
/// given.
class InsertCounter extends QueryInterceptor {
  int _count = 0;

  /// The INSERTs run since the last call.
  int take() {
    final count = _count;
    _count = 0;
    return count;
  }

  void _add(String statement) {
    if (statement.trimLeft().startsWith('INSERT')) _count++;
  }

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _add(statement);
    return super.runInsert(executor, statement, args);
  }

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _add(statement);
    return super.runCustom(executor, statement, args);
  }

  @override
  Future<void> runBatched(
    QueryExecutor executor,
    BatchedStatements statements,
  ) {
    for (final run in statements.arguments) {
      _add(statements.statements[run.statementIndex]);
    }
    return super.runBatched(executor, statements);
  }
}

/// Refuses a statement with more variables than the SQLite the app ships
/// takes; the library of a test host takes far more.
class VariableLimit extends QueryInterceptor {
  static const _most = 32766;

  void _check(List<Object?> args) {
    if (args.length > _most) {
      throw StateError('too many SQL variables: ${args.length}');
    }
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _check(args);
    return super.runSelect(executor, statement, args);
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _check(args);
    return super.runUpdate(executor, statement, args);
  }
}
