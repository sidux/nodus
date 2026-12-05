import 'dart:io';

import 'package:nodus/src/configuration.dart';
import 'package:nodus/src/tool/initializer.dart';
import 'package:nodus/src/tool/migration_generator.dart';
import 'package:test/test.dart';

void main() {
  test('init rejects target names that cannot become enum values', () {
    expect(
      () => parseInitOptions(['--target', 'switch']),
      throwsA(isA<NodusToolUsageException>()),
    );
    expect(
      () => parseInitOptions(['--target', 'in_memory']),
      throwsA(isA<NodusToolUsageException>()),
    );
    expect(parseInitOptions(['--target', 'rest_api']).target, 'rest_api');
  });

  test('Nodus lock round-trips tool-owned graph state', () {
    const lock = NodusLock(
      packageName: 'tasks_example',
      graphName: 'TasksExample',
      schemaVersion: 3,
      schemaFingerprint:
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      targets: ['supabase'],
      defaultTarget: 'supabase',
      sourceBoundaries: [
        NodusSourceBoundary(
          name: 'domain',
          sourceDirectories: ['domain'],
          forbiddenDirectories: ['application', 'infrastructure'],
          forbiddenPackages: ['flutter', 'supabase'],
        ),
      ],
    );

    final decoded = NodusLock.decode(lock.encode());

    expect(decoded.packageName, 'tasks_example');
    expect(decoded.graphName, 'TasksExample');
    expect(decoded.schemaVersion, 3);
    expect(decoded.targets, ['supabase']);
    expect(decoded.defaultTarget, 'supabase');
    expect(decoded.schemaFingerprint, lock.schemaFingerprint);
    expect(decoded.sourceBoundaries.single.name, 'domain');
    expect(decoded.sourceBoundaries.single.forbiddenPackages, [
      'flutter',
      'supabase',
    ]);
  });

  test('source boundaries only require the restrictions they use', () {
    final directoryOnly = NodusLock.decode('''
{
  "formatVersion": 1,
  "packageName": "tasks_example",
  "graphName": "TasksExample",
  "schemaVersion": 1,
  "targets": ["supabase"],
  "defaultTarget": "supabase",
  "sourceBoundaries": [{
    "name": "application",
    "sourceDirectories": ["application", "infrastructure"],
    "forbiddenDirectories": ["presentation"]
  }]
}
''');
    expect(directoryOnly.sourceBoundaries.single.forbiddenDirectories, [
      'presentation',
    ]);
    expect(directoryOnly.sourceBoundaries.single.forbiddenPackages, isEmpty);
    expect(directoryOnly.encode(), isNot(contains('"forbiddenPackages"')));

    final packageOnly = NodusLock.decode('''
{
  "formatVersion": 1,
  "packageName": "tasks_example",
  "graphName": "TasksExample",
  "schemaVersion": 1,
  "targets": ["supabase"],
  "defaultTarget": "supabase",
  "sourceBoundaries": [{
    "name": "domain",
    "sourceDirectories": ["domain"],
    "forbiddenPackages": ["flutter"]
  }]
}
''');
    expect(packageOnly.sourceBoundaries.single.forbiddenDirectories, isEmpty);
    expect(packageOnly.sourceBoundaries.single.forbiddenPackages, ['flutter']);
    expect(packageOnly.encode(), isNot(contains('"forbiddenDirectories"')));
  });

  test('source boundaries reject an empty restriction', () {
    expect(
      () => NodusLock.decode('''
{
  "formatVersion": 1,
  "packageName": "tasks_example",
  "graphName": "TasksExample",
  "schemaVersion": 1,
  "targets": ["supabase"],
  "defaultTarget": "supabase",
  "sourceBoundaries": [{
    "name": "domain",
    "sourceDirectories": ["domain"]
  }]
}
'''),
      throwsFormatException,
    );
  });

  test('push guards name a configured target and a qualified function', () {
    NodusLock decode(String guards) => NodusLock.decode('''
{
  "formatVersion": 1,
  "packageName": "tasks_example",
  "graphName": "TasksExample",
  "schemaVersion": 1,
  "targets": ["supabase"],
  "defaultTarget": "supabase",
  "pushGuards": $guards
}
''');

    final lock = decode('{"supabase": "public.account_may_push"}');
    expect(lock.pushGuards, {'supabase': 'public.account_may_push'});
    expect(NodusLock.decode(lock.encode()).pushGuards, lock.pushGuards);
    expect(
      () => decode('{"convex": "public.account_may_push"}'),
      throwsFormatException,
    );
    expect(
      () => decode('{"supabase": "account_may_push"}'),
      throwsFormatException,
    );
    expect(
      () => decode('{"supabase": "public.may_push(); drop table x"}'),
      throwsFormatException,
    );
  });

  test('init derives the graph and owns standard Drift setup', () {
    final root = Directory.systemTemp.createTempSync('nodus_init_');
    addTearDown(() => root.deleteSync(recursive: true));
    File('${root.path}/pubspec.yaml').writeAsStringSync('''
name: tasks_example
dependencies:
  nodus: any
''');
    Directory('${root.path}/lib').createSync();

    final lock = NodusInitializer(
      root: root,
      report: (_) {},
    ).initialize(parseInitOptions(['--target', 'supabase']));

    expect(lock.graphName, 'TasksExample');
    expect(lock.schemaVersion, 1);
    expect(lock.schemaFingerprint, isNull);
    expect(File('${root.path}/nodus.lock').existsSync(), isTrue);
    final build = File('${root.path}/build.yaml').readAsStringSync();
    expect(build, contains('lib/src/generated/nodus.runtime.g.dart'));
    expect(build, contains('nodus.lock'));
    expect(build, contains('include:\n            - lib/**'));
    expect(build, contains('exclude:\n            - lib/src/generated'));
    expect(build, isNot(contains('enabled: false')));
    expect(
      build,
      contains('tasks_example: lib/src/generated/nodus.runtime.g.dart'),
    );
  });

  test('init rejects a handwritten build configuration', () {
    final root = Directory.systemTemp.createTempSync('nodus_init_');
    addTearDown(() => root.deleteSync(recursive: true));
    File('${root.path}/pubspec.yaml').writeAsStringSync('name: fixture\n');
    Directory('${root.path}/lib').createSync();
    File('${root.path}/build.yaml').writeAsStringSync('targets: {}\n');

    expect(
      () => NodusInitializer(
        root: root,
        report: (_) {},
      ).initialize(const NodusInitOptions(target: 'supabase')),
      throwsA(isA<NodusToolUsageException>()),
    );
    expect(File('${root.path}/nodus.lock').existsSync(), isFalse);
  });
}
