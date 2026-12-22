import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nodus/nodus_supabase.dart';
import 'package:supabase/supabase.dart';
import 'package:test/test.dart';

import 'support/test_descriptor.dart';

void main() {
  test('one private change-signal channel per account, however many entity '
      'types the graph holds', () async {
    final client = SupabaseClient('https://example.invalid', 'test-anon-key');
    final backend = SupabaseSyncBackend.graph(
      client: client,
      accountId: _accountId,
      definition: _testGraphDefinition(
        descriptors: [
          const TestDescriptor<_TestEntity>(),
          const TestDescriptor<_OtherEntity>(
            entityType: 'Task',
            tableName: 'tasks',
            collaborationTableName: 'task_members',
          ),
        ],
        pullRpcName: 'pull_test_graph_changes',
      ),
    );
    addTearDown(() async {
      await backend.disposeRemoteChangeSignals();
      await client.dispose();
    });

    final channel = client.getChannels().single;
    expect(channel.topic, 'realtime:nodus:$_accountId');
    expect(channel.params['config'], containsPair('private', true));
    final config = channel.params['config'] as Map;
    expect(config['postgres_changes'] ?? const [], isEmpty);
  });

  test('a graph with no account has nothing to listen to', () async {
    final client = SupabaseClient('https://example.invalid', 'test-anon-key');
    final backend = SupabaseSyncBackend.graph(
      client: client,
      definition: _testGraphDefinition(),
    );
    addTearDown(() async {
      await backend.disposeRemoteChangeSignals();
      await client.dispose();
    });

    expect(client.getChannels(), isEmpty);
  });

  test('a change signal requests a pull, and so does a joined or rejoined '
      'channel, as changes committed before it was live never arrive as '
      'signals', () async {
    final client = SupabaseClient('https://example.invalid', 'test-anon-key');
    final backend = SupabaseSyncBackend.graph(
      client: client,
      accountId: _accountId,
      definition: _testGraphDefinition(),
    );
    addTearDown(() async {
      await backend.disposeRemoteChangeSignals();
      await client.dispose();
    });
    var signals = 0;
    final subscription = backend.remoteChangeSignals.listen((_) => signals++);
    addTearDown(subscription.cancel);
    final channel = client.getChannels().single;

    // Stands in for the server's join reply, which a test has no socket for.
    // ignore: invalid_use_of_internal_member
    channel.joinPush.trigger('ok', {});
    await pumpEventQueue();
    expect(signals, 1, reason: 'the join succeeded');

    channel.trigger('broadcast', {'event': 'change', 'payload': {}});
    await pumpEventQueue();
    expect(signals, 2, reason: 'a change was addressed to the account');

    channel.trigger('broadcast', {'event': 'other', 'payload': {}});
    await pumpEventQueue();
    expect(signals, 2, reason: 'only change signals request a pull');
  });

  test('snapshot lookup uses an RLS table read instead of an RPC', () async {
    const entityId = 'a0000000-0000-7000-8000-000000000010';
    late Uri requestUri;
    final httpClient = MockClient((request) async {
      requestUri = request.url;
      return http.Response(
        jsonEncode({'id': entityId, 'is_active': true, 'server_version': 4}),
        200,
        headers: const {'content-type': 'application/json'},
        request: request,
      );
    });
    final client = SupabaseClient(
      'https://example.invalid',
      'test-anon-key',
      httpClient: httpClient,
    );
    final backend = SupabaseSyncBackend.graph(
      client: client,
      definition: _testGraphDefinition(),
    );
    addTearDown(() async {
      await backend.disposeRemoteChangeSignals();
      await client.dispose();
    });

    final snapshot = await backend.fetchSnapshot(
      const TestDescriptor<_TestEntity>().parseIdentity(entityId),
    );

    expect(requestUri.path, '/rest/v1/notes');
    expect(requestUri.path, isNot(contains('/rpc/')));
    expect(requestUri.queryParameters['id'], 'eq.$entityId');
    expect(snapshot, isNotNull);
    expect(snapshot!.identity.rawId, entityId);
    expect(snapshot.serverVersion, ServerVersion(4));
    expect(snapshot.fields['isActive'], isTrue);
  });

  test('an unanswered request fails as retryable instead of holding the '
      'sync lane', () async {
    final unanswered = Completer<http.Response>();
    final client = SupabaseClient(
      'https://example.invalid',
      'test-anon-key',
      httpClient: MockClient((_) => unanswered.future),
    );
    final backend = SupabaseSyncBackend.graph(
      client: client,
      definition: _testGraphDefinition(),
      requestTimeout: const Duration(milliseconds: 20),
    );
    addTearDown(() async {
      await backend.disposeRemoteChangeSignals();
      await client.dispose();
    });

    await expectLater(
      backend.pull(afterSequence: ServerSequence.zero),
      throwsA(
        isA<RetryableSyncException>().having(
          (error) => error.code,
          'code',
          'request_timeout',
        ),
      ),
    );
  });

  test('PostgreSQL constraint codes retain typed sync meaning', () async {
    for (final expectation in [
      ('23503', SyncRejectionCategory.relationship, 'foreign_key_violation'),
      ('23505', SyncRejectionCategory.validation, 'unique_violation'),
      // Text holding U+0000, which no retry can ever store.
      ('22P05', SyncRejectionCategory.validation, 'invalid_operation'),
      ('22003', SyncRejectionCategory.validation, 'invalid_operation'),
    ]) {
      final fixture = _errorFixture(expectation.$1);
      addTearDown(fixture.dispose);

      await expectLater(
        fixture.backend.push(_createWork()),
        throwsA(
          isA<RejectedSyncException>()
              .having((error) => error.category, 'category', expectation.$2)
              .having((error) => error.code, 'code', expectation.$3),
        ),
      );
    }
  });

  test('work for an account that is not signed in waits instead of being '
      'judged under another identity', () async {
    var requests = 0;
    final client = SupabaseClient(
      'https://example.invalid',
      'test-anon-key',
      httpClient: MockClient((request) async {
        requests++;
        return http.Response('{}', 500, request: request);
      }),
    );
    final backend = SupabaseSyncBackend.graph(
      client: client,
      definition: _testGraphDefinition(),
      accountId: 'a0000000-0000-7000-8000-0000000000aa',
    );
    addTearDown(() async {
      await backend.disposeRemoteChangeSignals();
      await client.dispose();
    });
    final waits = isA<RetryableSyncException>().having(
      (error) => error.code,
      'code',
      'account_not_signed_in',
    );

    await expectLater(backend.push(_createWork()), throwsA(waits));
    await expectLater(
      backend.pull(afterSequence: ServerSequence.zero),
      throwsA(waits),
    );
    expect(requests, 0, reason: 'nothing is sent without the account');
  });

  test('a session refresh nobody answers fails as retryable instead of '
      'holding the sync lane', () async {
    const account = 'a0000000-0000-7000-8000-0000000000aa';
    final unanswered = Completer<http.Response>();
    final client = SupabaseClient(
      'https://example.invalid',
      'test-anon-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) {
        if (request.url.path.endsWith('/auth/v1/token')) {
          return unanswered.future;
        }
        throw StateError('Nothing may be sent without a session.');
      }),
    );
    await client.auth.setInitialSession(
      _sessionJson(account, _tokenExpiringAt(DateTime.utc(2026))),
    );
    expect(client.auth.currentSession?.isExpired, isTrue);
    final backend = SupabaseSyncBackend.graph(
      client: client,
      definition: _testGraphDefinition(),
      accountId: account,
      requestTimeout: const Duration(milliseconds: 20),
    );
    addTearDown(() async {
      await backend.disposeRemoteChangeSignals();
      unanswered.complete(http.Response('{}', 500));
      await client.dispose();
    });

    await expectLater(
      backend.pull(afterSequence: ServerSequence.zero),
      throwsA(
        isA<RetryableSyncException>().having(
          (error) => error.code,
          'code',
          'request_timeout',
        ),
      ),
    );
  });

  test('a request started for one account still carries that account\'s '
      'token when another account signs in before it is sent', () async {
    const accountA = 'a0000000-0000-7000-8000-0000000000aa';
    const accountB = 'b0000000-0000-7000-8000-0000000000bb';
    final authorizations = <String?>[];
    final client = SupabaseClient(
      'https://example.invalid',
      'test-anon-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        authorizations.add(request.headers['Authorization']);
        return http.Response(
          jsonEncode({
            'changes': <Object?>[],
            'nextSequence': 0,
            'hasMore': false,
          }),
          200,
          headers: const {'content-type': 'application/json'},
          request: request,
        );
      }),
    );
    await client.auth.recoverSession(_sessionJson(accountA, 'token-a'));
    final backend = SupabaseSyncBackend.graph(
      client: client,
      definition: _testGraphDefinition(),
      accountId: accountA,
    );
    addTearDown(() async {
      await backend.disposeRemoteChangeSignals();
      await client.dispose();
    });

    final pulling = backend.pull(afterSequence: ServerSequence.zero);
    await client.auth.recoverSession(_sessionJson(accountB, 'token-b'));
    await pulling;

    expect(client.auth.currentUser?.id, accountB);
    expect(authorizations, ['Bearer token-a']);
  });

  test('a session that ends mid-request leaves the work to retry, while a '
      'refusal of the work itself stays final', () async {
    final signedOut = _errorFixture(
      '42501',
      message: 'permission denied for function push_test_operations',
    );
    addTearDown(signedOut.dispose);
    await expectLater(
      signedOut.backend.push(_createWork()),
      throwsA(isA<RetryableSyncException>()),
    );

    final refused = _errorFixture('42501', message: 'Entity access denied');
    addTearDown(refused.dispose);
    await expectLater(
      refused.backend.push(_createWork()),
      throwsA(
        isA<RejectedSyncException>().having(
          (error) => error.category,
          'category',
          SyncRejectionCategory.authorization,
        ),
      ),
    );
  });

  test('a version conflict arrives as a PostgREST status code, never as a '
      'serialization failure PostgREST would retry', () async {
    final fixture = _errorFixture('PT409');
    addTearDown(fixture.dispose);

    await expectLater(
      fixture.backend.push(_createWork()),
      throwsA(isA<VersionConflictException>()),
    );
  });

  test('a push guard pauses the work instead of rejecting it', () async {
    final fixture = _errorFixture(pushPausedSqlState);
    addTearDown(fixture.dispose);

    await expectLater(
      fixture.backend.push(_createWork()),
      throwsA(
        isA<RetryableSyncException>().having(
          (error) => error.code,
          'code',
          pausedSyncCode,
        ),
      ),
    );
  });

  test(
    'malformed pull booleans become typed server-contract rejections',
    () async {
      final fixture = _fixture({
        'changes': <Object?>[],
        'nextSequence': 0,
        'hasMore': 'false',
      });
      addTearDown(fixture.dispose);

      await expectLater(
        fixture.backend.pull(afterSequence: ServerSequence.zero),
        throwsA(_serverContractRejection),
      );
    },
  );

  test('a fractional server version is set aside as unreadable instead of '
      'truncated, without holding back the page', () async {
    final fixture = _fixture({
      'changes': [
        {
          'sequence': 1,
          'entity_type': 'Note',
          'record': {
            'id': 'a0000000-0000-7000-8000-000000000001',
            'is_active': true,
            'server_version': 1,
          },
          'server_version': 1.5,
          'operation_id': null,
          'is_revocation': false,
        },
      ],
      'nextSequence': 1,
      'hasMore': false,
    });
    addTearDown(fixture.dispose);

    final page = await fixture.backend.pull(afterSequence: ServerSequence.zero);

    expect(page.changes, isEmpty);
    expect(
      page.unreadable.single.entityId,
      'a0000000-0000-7000-8000-000000000001',
    );
    expect(page.unreadable.single.serverSequence, ServerSequence(1));
    expect(page.nextSequence, ServerSequence(1));
  });

  test('a malformed remote ID is validated before identity construction and '
      'set aside as unreadable', () async {
    final fixture = _fixture({
      'changes': [
        {
          'sequence': 1,
          'entity_type': 'Note',
          'record': {'id': 42, 'is_active': true, 'server_version': 1},
          'server_version': 1,
          'operation_id': null,
          'is_revocation': false,
        },
      ],
      'nextSequence': 1,
      'hasMore': false,
    });
    addTearDown(fixture.dispose);

    final page = await fixture.backend.pull(afterSequence: ServerSequence.zero);

    expect(page.changes, isEmpty);
    expect(page.unreadable.single.entityId, '42');
  });

  test('an unreadable record is set aside while the rest of its page is '
      'read', () async {
    final fixture = _fixture({
      'changes': [
        {
          'sequence': 1,
          'entity_type': 'Note',
          'record': {
            'id': 'a0000000-0000-7000-8000-000000000001',
            'is_active': 'sometimes',
            'server_version': 1,
          },
          'server_version': 1,
          'operation_id': null,
          'is_revocation': false,
        },
        {
          'sequence': 2,
          'entity_type': 'Note',
          'record': {
            'id': 'a0000000-0000-7000-8000-000000000002',
            'is_active': true,
            'server_version': 1,
          },
          'server_version': 1,
          'operation_id': null,
          'is_revocation': false,
        },
      ],
      'nextSequence': 2,
      'hasMore': true,
    });
    addTearDown(fixture.dispose);

    final page = await fixture.backend.pull(afterSequence: ServerSequence.zero);

    expect(
      page.changes.single.identity.rawId,
      'a0000000-0000-7000-8000-000000000002',
    );
    expect(page.unreadable.single.serverSequence, ServerSequence(1));
    expect(page.hasMore, isTrue);
  });

  test('a change recorded before a field existed decodes with the field\'s '
      'default, or null when it has none and may be empty', () async {
    final fixture = _fixture(
      {
        'changes': [
          {
            'sequence': 1,
            'entity_type': 'Note',
            'record': {
              'id': 'a0000000-0000-7000-8000-000000000001',
              'is_active': true,
              'server_version': 1,
            },
            'server_version': 1,
            'operation_id': null,
            'is_revocation': false,
          },
        ],
        'nextSequence': 1,
        'hasMore': false,
      },
      descriptors: const [
        TestDescriptor<_TestEntity>(
          fields: [
            ..._laterFields,
            EntityFieldDescriptor(
              name: 'priority',
              columnName: 'priority',
              kind: EntityFieldKind.integer,
              nullable: false,
              mutable: true,
              conflictPolicy: FieldConflictPolicy.localWins,
              hasProtocolDefault: true,
              protocolDefault: 0,
            ),
            EntityFieldDescriptor(
              name: 'note',
              columnName: 'note',
              kind: EntityFieldKind.text,
              nullable: true,
              mutable: true,
              conflictPolicy: FieldConflictPolicy.localWins,
            ),
          ],
        ),
      ],
    );
    addTearDown(fixture.dispose);

    final result = await fixture.backend.pull(
      afterSequence: ServerSequence.zero,
    );

    final fields = result.changes.single.fields;
    expect(fields['priority'], 0);
    expect(fields['note'], isNull);
  });

  test('a change missing a required field without a default is still not '
      'read, and is set aside as unreadable', () async {
    final fixture = _fixture({
      'changes': [
        {
          'sequence': 1,
          'entity_type': 'Note',
          'record': {
            'id': 'a0000000-0000-7000-8000-000000000001',
            'server_version': 1,
          },
          'server_version': 1,
          'operation_id': null,
          'is_revocation': false,
        },
      ],
      'nextSequence': 1,
      'hasMore': false,
    });
    addTearDown(fixture.dispose);

    final page = await fixture.backend.pull(afterSequence: ServerSequence.zero);

    expect(page.changes, isEmpty);
    expect(page.unreadable.single.serverSequence, ServerSequence(1));
  });

  test('record and envelope server versions must match, or the change is '
      'set aside as unreadable', () async {
    final fixture = _fixture({
      'changes': [
        {
          'sequence': 1,
          'entity_type': 'Note',
          'record': {
            'id': 'a0000000-0000-7000-8000-000000000001',
            'is_active': true,
            'server_version': 1,
          },
          'server_version': 2,
          'operation_id': null,
          'is_revocation': false,
        },
      ],
      'nextSequence': 1,
      'hasMore': false,
    });
    addTearDown(fixture.dispose);

    final page = await fixture.backend.pull(afterSequence: ServerSequence.zero);

    expect(page.changes, isEmpty);
    expect(page.unreadable.single.serverSequence, ServerSequence(1));
  });

  test('push response identity must match the submitted operation', () async {
    final fixture = _pushFixture(
      recordId: 'a0000000-0000-7000-8000-000000000099',
      operationId: 'a0000000-0000-7000-8000-000000000002',
    );
    addTearDown(fixture.dispose);

    await expectLater(
      fixture.backend.push(_createWork()),
      throwsA(_serverContractRejection),
    );
  });

  test('push receipt must match the submitted operation', () async {
    final fixture = _pushFixture(
      recordId: 'a0000000-0000-7000-8000-000000000001',
      operationId: 'a0000000-0000-7000-8000-000000000099',
    );
    addTearDown(fixture.dispose);

    await expectLater(
      fixture.backend.push(_createWork()),
      throwsA(_serverContractRejection),
    );
  });

  test('push responses preserve typed ordered-scope versions', () async {
    final fixture = _pushFixture(
      recordId: 'a0000000-0000-7000-8000-000000000001',
      operationId: 'a0000000-0000-7000-8000-000000000002',
      scopeVersion: 3,
    );
    addTearDown(fixture.dispose);

    final result = await fixture.backend.push(_createWork());

    expect(result.orderScopeVersions.single.version, OrderScopeVersion(3));
    expect(result.orderScopeVersions.single.scope, const {'sourceId': 'lane'});
  });

  test(
    'push responses decode every related canonical acknowledgement',
    () async {
      const relatedId = 'a0000000-0000-7000-8000-000000000003';
      final fixture = _pushFixture(
        recordId: 'a0000000-0000-7000-8000-000000000001',
        operationId: 'a0000000-0000-7000-8000-000000000002',
        relatedChanges: const [
          {
            'entityType': 'Note',
            'record': {
              'id': relatedId,
              'is_active': false,
              'server_version': 4,
            },
            'serverVersion': 4,
            'sequence': 2,
            'operationId': 'a0000000-0000-7000-8000-000000000002',
          },
        ],
      );
      addTearDown(fixture.dispose);

      final result = await fixture.backend.push(_createWork());

      expect(result.relatedChanges, hasLength(1));
      expect(result.relatedChanges.single.identity.rawId, relatedId);
      expect(result.relatedChanges.single.serverVersion, ServerVersion(4));
      expect(result.relatedChanges.single.fields['isActive'], isFalse);
    },
  );
}

final _serverContractRejection = isA<RejectedSyncException>().having(
  (error) => error.category,
  'category',
  SyncRejectionCategory.serverContract,
);

const _laterFields = [
  EntityFieldDescriptor(
    name: 'id',
    columnName: 'id',
    kind: EntityFieldKind.uuid,
    nullable: false,
    mutable: false,
    conflictPolicy: FieldConflictPolicy.serverWins,
  ),
  EntityFieldDescriptor(
    name: 'isActive',
    columnName: 'is_active',
    kind: EntityFieldKind.boolean,
    nullable: false,
    mutable: true,
    conflictPolicy: FieldConflictPolicy.localWins,
  ),
  EntityFieldDescriptor(
    name: 'serverVersion',
    columnName: 'server_version',
    kind: EntityFieldKind.integer,
    nullable: false,
    mutable: false,
    conflictPolicy: FieldConflictPolicy.serverWins,
  ),
];

/// The client reads a session's expiry from its token.
String _tokenExpiringAt(DateTime expiresAt) => [
  {'alg': 'HS256', 'typ': 'JWT'},
  {'exp': expiresAt.millisecondsSinceEpoch ~/ 1000},
  'signature',
].map((part) => base64Url.encode(utf8.encode(jsonEncode(part)))).join('.');

String _sessionJson(String userId, String accessToken) => jsonEncode({
  'access_token': accessToken,
  'token_type': 'bearer',
  'expires_in': 3600,
  'expires_at':
      DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
      1000,
  'refresh_token': 'refresh-$accessToken',
  'user': {
    'id': userId,
    'aud': 'authenticated',
    'app_metadata': <String, Object?>{},
    'user_metadata': <String, Object?>{},
    'created_at': '2026-10-31T00:00:00Z',
  },
});

_SupabaseFixture _fixture(
  Object response, {
  List<EntityDescriptorBase> descriptors = const [
    TestDescriptor<_TestEntity>(),
  ],
}) {
  final httpClient = MockClient(
    (request) async => http.Response(
      jsonEncode(response),
      200,
      headers: const {'content-type': 'application/json'},
      request: request,
    ),
  );
  final client = SupabaseClient(
    'https://example.invalid',
    'test-anon-key',
    httpClient: httpClient,
  );
  final backend = SupabaseSyncBackend.graph(
    client: client,
    definition: _testGraphDefinition(descriptors: descriptors),
  );
  return _SupabaseFixture(backend: backend, client: client);
}

_SupabaseFixture _pushFixture({
  required String recordId,
  required String operationId,
  int? scopeVersion,
  List<JsonMap> relatedChanges = const [],
}) => _fixture([
  {
    'record': {'id': recordId, 'is_active': true, 'server_version': 1},
    'serverVersion': 1,
    'sequence': 1,
    'operationId': operationId,
    'scopeVersions': scopeVersion == null
        ? const []
        : [
            {
              'scope': {'sourceId': 'lane'},
              'version': scopeVersion,
            },
          ],
    'relatedChanges': relatedChanges,
  },
]);

_SupabaseFixture _errorFixture(
  String code, {
  String message = 'constraint rejected',
}) {
  final httpClient = MockClient(
    (request) async => http.Response(
      jsonEncode({
        'code': code,
        'message': message,
        'details': null,
        'hint': null,
      }),
      409,
      headers: const {'content-type': 'application/json'},
      request: request,
    ),
  );
  final client = SupabaseClient(
    'https://example.invalid',
    'test-anon-key',
    httpClient: httpClient,
  );
  final backend = SupabaseSyncBackend.graph(
    client: client,
    definition: _testGraphDefinition(),
  );
  return _SupabaseFixture(backend: backend, client: client);
}

EntityGraphDefinition _testGraphDefinition({
  List<EntityDescriptorBase> descriptors = const [
    TestDescriptor<_TestEntity>(),
  ],
  String pullRpcName = 'pull_test_changes',
}) => EntityGraphDefinition(
  schemaVersion: 1,
  descriptors: descriptors,
  relationships: const [],
  syncBindings: [
    for (final descriptor in descriptors)
      SyncBindingDefinition(
        entityType: descriptor.entityType,
        mode: SyncMode.replicated,
        target: SyncTargetId.testOnly,
      ),
  ],
  pullRpcName: pullRpcName,
);

PushSyncWorkItem _createWork() {
  const entityId = 'a0000000-0000-7000-8000-000000000001';
  const descriptor = TestDescriptor<_TestEntity>();
  return PushSyncWorkItem(
    target: SyncTargetId.testOnly,
    id: 1,
    operation: CreatePushOperation(
      operationId: SyncOperationId('a0000000-0000-7000-8000-000000000002'),
      identity: descriptor.parseIdentity(entityId),
      baseServerVersion: ServerVersion.zero,
      localRevision: 1,
      protocolVersion: descriptor.protocolVersion,
      patch: EntityPatch.fromWire(const {'id': entityId, 'isActive': true}),
    ),
    pushKind: PushSyncWorkKind.statePatch,
    status: SyncWorkStatus.pending,
    attemptCount: 0,
    createdAt: DateTime.utc(2026, 7, 12),
    nextAttemptAt: null,
  );
}

final class _SupabaseFixture {
  const _SupabaseFixture({required this.backend, required this.client});

  final SupabaseSyncBackend backend;
  final SupabaseClient client;

  Future<void> dispose() async {
    await backend.disposeRemoteChangeSignals();
    await client.dispose();
  }
}

final class _TestEntity {}

final class _OtherEntity {}

const _accountId = 'a0000000-0000-7000-8000-0000000000a1';
