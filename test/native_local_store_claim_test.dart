@Tags(['flutter'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nodus/nodus_flutter.dart';
import 'package:nodus/src/native_store_claim.dart';
import 'package:path/path.dart' as path;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const store = ApplicationSupportNodusLocalStore();
  late Directory support;
  late String storePath;

  setUp(() {
    support = Directory.systemTemp.createTempSync('nodus_claim_');
    storePath = path.join(support.path, 'fixture', 'nodus', 'account-1.sqlite');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => support.path,
        );
  });
  tearDown(() => support.deleteSync(recursive: true));

  Future<QueryExecutor> open() async {
    final executor = await store.open(
      packageName: 'fixture',
      accountId: 'account-1',
    );
    await executor.ensureOpen(_NoMigrations());
    return executor;
  }

  Future<LocalStoreInUseException> refusedOpen() async {
    try {
      final executor = await open();
      await executor.close();
    } on LocalStoreInUseException catch (inUse) {
      return inUse;
    }
    fail('The store opened while another graph owned it.');
  }

  test('a second open in the process is refused until the first executor '
      'closes', () async {
    final first = await open();

    final refused = await refusedOpen();
    var available = false;
    unawaited(refused.available.then((_) => available = true));
    await pumpEventQueue();
    expect(available, isFalse);

    await first.close();
    await refused.available.timeout(_soon);
    final second = await open();
    await second.close();
  });

  test('asking for the store reaches the release handler of the session '
      'that opened it', () async {
    final releaseRequested = Completer<void>();
    final owner = await LocalStoreReleaseRequests.runWith(
      releaseRequested.complete,
      open,
    );

    final refused = await refusedOpen();
    expect(releaseRequested.isCompleted, isFalse);
    refused.requestRelease();
    await releaseRequested.future.timeout(_soon);

    await owner.close();
    await refused.available.timeout(_soon);
  });

  test('another isolate is refused a store this isolate holds, asks for it, '
      'and claims it once released', () async {
    final releaseRequested = Completer<void>();
    final owner = await LocalStoreReleaseRequests.runWith(
      releaseRequested.complete,
      open,
    );
    final events = ReceivePort();
    addTearDown(events.close);
    final messages = StreamIterator<Object?>(events);

    await Isolate.spawn(_claimFromAnotherIsolate, (storePath, events.sendPort));

    expect(await _next(messages), 'in use');
    await releaseRequested.future.timeout(_soon);
    await owner.close();
    expect(await _next(messages), 'claimed');
  });

  test('a store whose owner isolate ends without closing becomes available '
      'and is taken over', () async {
    final owner = await _OtherIsolateOwner.spawn(storePath);

    final refused = await refusedOpen();
    refused.requestRelease();
    expect(await _next(owner.events), 'release requested');
    owner.end();
    await refused.available.timeout(_soon);

    final executor = await open();
    await refusedOpen();
    await executor.close();
  });

  test('claimants that find the same silent owner leave one owner', () async {
    final owner = await _OtherIsolateOwner.spawn(storePath);
    owner.end();
    await owner.ended.timeout(_soon);

    Future<Object> attempt() => claimNativeStore(
      storePath,
      ownerAnswerTimeout: const Duration(milliseconds: 100),
    ).then<Object>((claim) => claim, onError: (Object error) => error);
    final outcomes = await Future.wait([attempt(), attempt()]);

    expect(outcomes.whereType<NativeStoreClaim>(), hasLength(1));
    expect(outcomes.whereType<LocalStoreInUseException>(), hasLength(1));
    outcomes.whereType<NativeStoreClaim>().single.release();
    final executor = await open();
    await executor.close();
  });

  test(
    'deleting a store another graph holds fails and keeps its files',
    () async {
      final owner = await open();
      await owner.runCustom('create table notes (id text)');

      await expectLater(
        store.delete(packageName: 'fixture', accountId: 'account-1'),
        throwsA(isA<LocalStoreInUseException>()),
      );
      expect(File(storePath).existsSync(), isTrue);

      await owner.close();
      await store.delete(packageName: 'fixture', accountId: 'account-1');
      expect(File(storePath).existsSync(), isFalse);
    },
  );

  test('a second session waits for the store and opens it once it takes the '
      'store over', () async {
    AccountEntityGraphSession<_Graph, _Account> session() =>
        AccountEntityGraphSession(
          open: (accountId) async {
            final executor = await store.open(
              packageName: 'fixture',
              accountId: accountId.value,
            );
            await executor.ensureOpen(_NoMigrations());
            return _Graph(executor);
          },
          close: (graph) => graph.executor.close(),
        );
    final first = session();
    final second = session();

    await first.switchAccount(_accountId);
    await second.switchAccount(_accountId);
    expect(first.state, isA<AccountEntityGraphReady<_Graph, _Account>>());
    expect(
      second.state,
      isA<AccountEntityGraphStoreInUse<_Graph, _Account>>().having(
        (state) => state.handedOver,
        'handedOver',
        isFalse,
      ),
    );

    final secondReady = second.states.firstWhere(
      (state) => state is AccountEntityGraphReady<_Graph, _Account>,
    );
    await second.takeOverStore();
    await secondReady.timeout(_soon);
    expect(
      first.state,
      isA<AccountEntityGraphStoreInUse<_Graph, _Account>>().having(
        (state) => state.handedOver,
        'handedOver',
        isTrue,
      ),
    );

    await second.dispose();
    await first.dispose();
  });
}

const _soon = Duration(seconds: 5);

final _accountId = parseLocalId<_Account>(
  'a0000000-0000-7000-8000-000000000001',
);

Future<Object?> _next(StreamIterator<Object?> messages) async {
  if (!await messages.moveNext().timeout(_soon)) {
    fail('The other isolate stopped reporting.');
  }
  return messages.current;
}

/// Claims [storePath] from a spawned isolate and reports what happened.
Future<void> _claimFromAnotherIsolate((String, SendPort) args) async {
  final (storePath, events) = args;
  try {
    (await claimNativeStore(storePath)).release();
    events.send('claimed without waiting');
  } on LocalStoreInUseException catch (inUse) {
    events.send('in use');
    inUse.requestRelease();
    await inUse.available;
    (await claimNativeStore(storePath)).release();
    events.send('claimed');
  }
}

/// Holds [storePath] from a spawned isolate until told to end, which it does
/// without releasing the store.
Future<void> _holdStore((String, SendPort) args) async {
  final (storePath, events) = args;
  final commands = ReceivePort();
  await claimNativeStore(
    storePath,
    onReleaseRequested: () => events.send('release requested'),
  );
  events.send(commands.sendPort);
  await commands.firstWhere((command) => command == 'end');
  Isolate.exit();
}

/// A spawned isolate that owns a store.
final class _OtherIsolateOwner {
  _OtherIsolateOwner._(this.events, this._commands, this.ended);

  static Future<_OtherIsolateOwner> spawn(String storePath) async {
    final events = ReceivePort();
    final exit = ReceivePort();
    addTearDown(events.close);
    final messages = StreamIterator<Object?>(events);
    await Isolate.spawn(_holdStore, (
      storePath,
      events.sendPort,
    ), onExit: exit.sendPort);
    final commands = await _next(messages) as SendPort;
    return _OtherIsolateOwner._(messages, commands, exit.first);
  }

  final StreamIterator<Object?> events;
  final SendPort _commands;
  final Future<void> ended;

  /// Ends the isolate without releasing its claim.
  void end() => _commands.send('end');
}

final class _Account {}

final class _Graph {
  const _Graph(this.executor);

  final QueryExecutor executor;
}

final class _NoMigrations extends QueryExecutorUser {
  @override
  int get schemaVersion => 1;

  @override
  Future<void> beforeOpen(
    QueryExecutor executor,
    OpeningDetails details,
  ) async {}
}
