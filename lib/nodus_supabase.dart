/// Descriptor-driven Supabase synchronization for generated Nodus graphs, and
/// the typed Edge Function and RPC adapter for online-only operations.
library;

export 'nodus.dart';

import 'dart:async';

import 'package:nodus/nodus.dart';
import 'package:supabase/supabase.dart';

typedef _TestFunctionInvoker =
    Future<Object?> Function(String name, Object? body);
typedef _TestRpcInvoker =
    Future<Object?> Function(String name, Map<String, Object?>? params);

/// Executes typed, irreducible Supabase RPC and Edge Function capabilities.
///
/// This adapter owns only transport mechanics and failure normalization. It is
/// deliberately separate from [SupabaseSyncBackend]: capability calls are
/// immediate online request/response boundaries and never become an alternate
/// entity persistence, cache, synchronization, or retry path.
final class SupabaseExternalCapabilityAdapter {
  /// With [requiresSignedIn], a call without a signed-in session fails
  /// with [ExternalCapabilityFailureKind.authentication] before it reaches
  /// the network, such as while someone uses the app without an account.
  const SupabaseExternalCapabilityAdapter(
    SupabaseClient client, {
    bool requiresSignedIn = false,
  }) : _client = client,
       _requiresSignedIn = requiresSignedIn,
       _testFunctionInvoker = null,
       _testRpcInvoker = null;

  /// Creates a transport-free adapter for focused capability tests.
  const SupabaseExternalCapabilityAdapter.forTesting({
    Future<Object?> Function(String name, Object? body)? invokeFunction,
    Future<Object?> Function(String name, Map<String, Object?>? params)?
    callRpc,
  }) : _client = null,
       _requiresSignedIn = false,
       _testFunctionInvoker = invokeFunction,
       _testRpcInvoker = callRpc;

  final SupabaseClient? _client;
  final bool _requiresSignedIn;
  final _TestFunctionInvoker? _testFunctionInvoker;
  final _TestRpcInvoker? _testRpcInvoker;

  Future<Response> invokeFunction<Request, Response>(
    ExternalCapabilityContract<Request, Response> contract,
    Request request,
  ) async {
    _requireSession(contract.name);
    final body = _encode(contract, request);
    final Object? data;
    try {
      final testInvoker = _testFunctionInvoker;
      data = testInvoker == null
          ? (await _requireClient().functions.invoke(
              contract.name,
              body: body,
            )).data
          : await testInvoker(contract.name, body);
    } on ExternalCapabilityException {
      rethrow;
    } on FunctionException catch (error) {
      throw _functionFailure(contract.name, error);
    } on FormatException catch (error) {
      throw _invalidResponse(contract.name, null, error);
    } on TimeoutException catch (error) {
      throw _unavailableFailure(contract.name, error);
    } catch (error) {
      throw _transportFailure(contract.name, error);
    }
    return _decode(contract, data);
  }

  Future<Response> callRpc<Request, Response>(
    ExternalCapabilityContract<Request, Response> contract,
    Request request,
  ) async {
    _requireSession(contract.name);
    final encoded = _encode(contract, request);
    final params = _rpcParams(contract.name, encoded);
    final Object? data;
    try {
      final testInvoker = _testRpcInvoker;
      data = testInvoker == null
          ? await _requireClient().rpc(contract.name, params: params)
          : await testInvoker(contract.name, params);
    } on ExternalCapabilityException {
      rethrow;
    } on PostgrestException catch (error) {
      throw _rpcFailure(contract.name, error);
    } on FormatException catch (error) {
      throw _invalidResponse(contract.name, null, error);
    } on TimeoutException catch (error) {
      throw _unavailableFailure(contract.name, error);
    } catch (error) {
      throw _transportFailure(contract.name, error);
    }
    return _decode(contract, data);
  }

  void _requireSession(String capability) {
    if (!_requiresSignedIn || _client?.auth.currentSession != null) return;
    throw ExternalCapabilityException(
      capability: capability,
      kind: ExternalCapabilityFailureKind.authentication,
      code: 'not_signed_in',
      message: 'The external capability needs a signed-in account.',
    );
  }

  SupabaseClient _requireClient() =>
      _client ??
      (throw StateError(
        'This test adapter has no invoker for the requested capability.',
      ));

  static Object? _encode<Request, Response>(
    ExternalCapabilityContract<Request, Response> contract,
    Request request,
  ) {
    try {
      return contract.encodeRequest(request);
    } on ExternalCapabilityException {
      rethrow;
    } catch (error) {
      throw ExternalCapabilityException(
        capability: contract.name,
        kind: ExternalCapabilityFailureKind.invalidRequest,
        code: 'invalid_request',
        message: 'Failed to encode the external capability request.',
        cause: error,
      );
    }
  }

  static Response _decode<Request, Response>(
    ExternalCapabilityContract<Request, Response> contract,
    Object? response,
  ) {
    try {
      return contract.decodeResponse(response);
    } on ExternalCapabilityException {
      rethrow;
    } on FormatException catch (error) {
      throw _invalidResponse(contract.name, response, error);
    } on TypeError catch (error) {
      throw _invalidResponse(contract.name, response, error);
    } on ArgumentError catch (error) {
      throw _invalidResponse(contract.name, response, error);
    }
  }

  static ExternalCapabilityException _invalidResponse(
    String capability,
    Object? response,
    Object error,
  ) => ExternalCapabilityException(
    capability: capability,
    kind: ExternalCapabilityFailureKind.invalidResponse,
    code: 'invalid_response',
    message: 'The external capability returned an invalid response.',
    details: response,
    cause: error,
  );

  static Map<String, Object?>? _rpcParams(String capability, Object? encoded) {
    if (encoded == null) return null;
    if (encoded is Map<String, Object?>) return encoded;
    if (encoded is Map) {
      final params = <String, Object?>{};
      for (final entry in encoded.entries) {
        if (entry.key is! String) {
          throw ExternalCapabilityException(
            capability: capability,
            kind: ExternalCapabilityFailureKind.invalidRequest,
            code: 'invalid_rpc_params',
            message: 'Supabase RPC parameter names must be strings.',
            details: encoded,
          );
        }
        params[entry.key as String] = entry.value;
      }
      return params;
    }
    throw ExternalCapabilityException(
      capability: capability,
      kind: ExternalCapabilityFailureKind.invalidRequest,
      code: 'invalid_rpc_params',
      message: 'Supabase RPC requests must encode to a map or null.',
      details: encoded,
    );
  }

  static ExternalCapabilityException _functionFailure(
    String capability,
    FunctionException error,
  ) {
    final kind = switch (error.status) {
      401 => ExternalCapabilityFailureKind.authentication,
      403 => ExternalCapabilityFailureKind.authorization,
      408 || 429 => ExternalCapabilityFailureKind.unavailable,
      >= 500 => ExternalCapabilityFailureKind.unavailable,
      _ => ExternalCapabilityFailureKind.rejected,
    };
    final code = _remoteErrorCode(error.details) ?? 'function_${error.status}';
    return ExternalCapabilityException(
      capability: capability,
      kind: kind,
      code: code,
      message:
          _remoteErrorMessage(error.details) ??
          error.reasonPhrase ??
          'Supabase Edge Function request failed.',
      statusCode: error.status,
      details: error.details,
      cause: error,
    );
  }

  static ExternalCapabilityException _rpcFailure(
    String capability,
    PostgrestException error,
  ) {
    final kind = switch (error.code) {
      'PGRST301' => ExternalCapabilityFailureKind.authentication,
      '42501' => ExternalCapabilityFailureKind.authorization,
      final code when code != null && code.startsWith('08') =>
        ExternalCapabilityFailureKind.unavailable,
      _ => ExternalCapabilityFailureKind.rejected,
    };
    return ExternalCapabilityException(
      capability: capability,
      kind: kind,
      code: error.code ?? 'rpc_rejected',
      message: error.message,
      details: error.details,
      cause: error,
    );
  }

  static ExternalCapabilityException _unavailableFailure(
    String capability,
    Object error,
  ) => ExternalCapabilityException(
    capability: capability,
    kind: ExternalCapabilityFailureKind.unavailable,
    code: 'request_timeout',
    message: 'The external capability timed out.',
    cause: error,
  );

  static ExternalCapabilityException _transportFailure(
    String capability,
    Object error,
  ) => ExternalCapabilityException(
    capability: capability,
    kind: ExternalCapabilityFailureKind.unavailable,
    code: 'transport_unavailable',
    message: 'The external capability transport is unavailable.',
    cause: error,
  );

  static String? _remoteErrorCode(Object? details) {
    if (details is! Map) return null;
    final error = details['error'];
    if (error is Map) return error['code']?.toString();
    return details['code']?.toString();
  }

  static String? _remoteErrorMessage(Object? details) {
    if (details is! Map) return null;
    final error = details['error'];
    if (error is Map) return error['message']?.toString();
    if (error is String && error.trim().isNotEmpty) return error;
    return details['message']?.toString();
  }
}

/// Generic Supabase transport for a generated entity graph.
///
/// Entity-specific RPC names, Realtime subscriptions, and row decoding are
/// derived from descriptors, so features do not need handwritten backends.
final class SupabaseSyncBackend
    implements
        PushPullSyncAdapter,
        SnapshotSyncAdapter,
        RemoteChangeSignalSource {
  SupabaseSyncBackend({
    required SupabaseClient client,
    required EntityDescriptorBase descriptor,
    Duration requestTimeout = defaultRequestTimeout,
  }) : this._definition(
         client: client,
         definition: EntityGraphDefinition.single(descriptor),
         requestTimeout: requestTimeout,
       );

  /// [accountId] names the account whose graph this backend serves. While
  /// another account, or nobody, is signed in on [client], requests are not
  /// sent and fail as retryable, so the server never judges that account's
  /// pending work under someone else's identity and rejects it for good.
  SupabaseSyncBackend.graph({
    required SupabaseClient client,
    required EntityGraphDefinition definition,
    String? accountId,
    Duration requestTimeout = defaultRequestTimeout,
  }) : this._definition(
         client: client,
         definition: definition,
         accountId: accountId,
         requestTimeout: requestTimeout,
       );

  SupabaseSyncBackend._definition({
    required SupabaseClient client,
    required this.definition,
    required this.requestTimeout,
    String? accountId,
  }) : _client = client,
       _accountId = accountId,
       _descriptors = Map.unmodifiable({
         for (final descriptor in definition.descriptors)
           descriptor.entityType: descriptor,
       }),
       _pullRpcName = definition.pullRpcName {
    final tables = <String>{
      for (final descriptor in definition.descriptors) descriptor.tableName,
      for (final descriptor in definition.descriptors)
        ?descriptor.collaborationTableName,
      // Changes addressed to this user, such as a revoked access, which the
      // entity tables no longer show them.
      'local_entity_changes',
    }.toList(growable: false)..sort();
    _channel = _subscribeGraph(tables);
  }

  /// Bounds every request so an unanswered one, such as a half-open
  /// connection after a network change, fails as retryable instead of
  /// holding its sync lane. Pushes are idempotent by operation ID.
  static const defaultRequestTimeout = Duration(seconds: 30);

  final SupabaseClient _client;
  final String? _accountId;
  @override
  final EntityGraphDefinition definition;
  final Duration requestTimeout;
  final Map<String, EntityDescriptorBase> _descriptors;
  final String _pullRpcName;
  final StreamController<void> _remoteChanges = StreamController.broadcast();
  late final RealtimeChannel _channel;
  bool _disposed = false;

  @override
  Stream<void> get remoteChangeSignals => _remoteChanges.stream;

  @override
  Future<PushResult> push(PushSyncWorkItem item) async {
    final accessToken = await _accountAccessToken();
    try {
      final descriptor = _descriptorFor(item.operation.identity.entityType);
      item = item.upcast(descriptor);
      final payload = item.operation.toRemoteWire();
      _validateEntityType(payload['entityType'], descriptor);
      final response = await _bounded(
        _asAccount(
          _client.rpc(
            'push_${descriptor.tableName}_operations',
            params: {
              'p_operations': [payload],
            },
          ),
          accessToken,
        ),
      );
      final results = _list(response);
      if (results.length != 1) {
        throw FormatException(
          'Expected one push result, received ${results.length}.',
        );
      }
      final result = _map(results.single);
      final fields = _decodeRecord(result['record'], descriptor);
      final remoteFields = RemoteEntityFields.decode(
        descriptor,
        fields,
        complete: true,
      );
      final sourceOperationId = result['operationId'] == null
          ? throw const FormatException(
              'Push response is missing its operation receipt.',
            )
          : parseSyncOperationId(result['operationId'].toString());
      final serverVersion = parseServerVersion(result['serverVersion']);
      final relatedChanges = <RemoteEntityChange>[];
      for (final value in switch (result['relatedChanges']) {
        null => const <Object?>[],
        final value => _list(value),
      }) {
        final related = _map(value);
        final relatedType = related['entityType'];
        if (relatedType is! String || relatedType.isEmpty) {
          throw const FormatException(
            'Related push response is missing its entity type.',
          );
        }
        final relatedDescriptor = _descriptorFor(relatedType);
        final relatedFields = RemoteEntityFields.decode(
          relatedDescriptor,
          _decodeRecord(related['record'], relatedDescriptor),
          complete: true,
        );
        relatedChanges.add(
          RemoteEntityChange(
            identity: relatedFields.identity,
            serverVersion: parseServerVersion(related['serverVersion']),
            fields: relatedFields,
            serverSequence: parseServerSequence(related['sequence']),
            sourceOperationId: related['operationId'] == null
                ? throw const FormatException(
                    'Related push response is missing its operation receipt.',
                  )
                : parseSyncOperationId(related['operationId'].toString()),
          ),
        );
      }
      final pushResult = PushResult(
        orderScopeVersions: switch (result['scopeVersions']) {
          null => const [],
          final source => _list(source).map(OrderScopeVersionReceipt.fromWire),
        },
        canonicalChange: RemoteEntityChange(
          identity: remoteFields.identity,
          serverVersion: serverVersion,
          fields: remoteFields,
          serverSequence: parseServerSequence(result['sequence']),
          sourceOperationId: sourceOperationId,
        ),
        relatedChanges: relatedChanges,
        converged: result['converged'] == true,
      );
      pushResult.validateFor(item);
      return pushResult;
    } on PostgrestException catch (error) {
      throw _mapPostgrestError(error);
    } on FormatException catch (error) {
      throw RejectedSyncException.serverContract(
        code: 'invalid_server_response',
        message: error.message,
      );
    } on ArgumentError catch (error) {
      throw RejectedSyncException.validation(
        code: 'invalid_local_operation',
        message: error.message?.toString() ?? error.toString(),
      );
    }
  }

  @override
  Future<PullResult> pull({required ServerSequence afterSequence}) async {
    final accessToken = await _accountAccessToken();
    try {
      final response = await _bounded(
        _asAccount(
          _client.rpc(
            _pullRpcName,
            params: {'p_after_sequence': afterSequence.value},
          ),
          accessToken,
        ),
      );
      final envelope = _map(response);
      final rows = _list(envelope['changes']);
      final unreadable = <UnreadableRemoteChange>[];
      final changes = rows
          .map((value) {
            final row = _map(value);
            try {
              return _decodeChange(row);
            } on Object catch (error) {
              // One record this app cannot read must not hold back the
              // rest; the device parks it and reads the entity again later.
              final sequence = row['sequence'];
              final record = row['record'];
              final id = record is Map
                  ? record[EntityConventions.idColumnName]
                  : row['entity_id'];
              if (sequence == null || id == null) rethrow;
              unreadable.add(
                UnreadableRemoteChange(
                  entityType:
                      row['entity_type']?.toString() ??
                      _singleDescriptor.entityType,
                  entityId: id.toString(),
                  serverSequence: parseServerSequence(sequence),
                  error: error.toString(),
                ),
              );
              return null;
            }
          })
          .nonNulls
          .toList(growable: false);

      return PullResult(
        requestedAfter: afterSequence,
        changes: changes,
        unreadable: unreadable,
        nextSequence: parseServerSequence(envelope['nextSequence']),
        hasMore: _bool(envelope['hasMore'], 'hasMore'),
      );
    } on PostgrestException catch (error) {
      throw _mapPostgrestError(error);
    } on FormatException catch (error) {
      throw RejectedSyncException.serverContract(
        code: 'invalid_server_response',
        message: error.message,
      );
    } on ArgumentError catch (error) {
      throw RejectedSyncException.serverContract(
        code: 'invalid_server_response',
        message: error.message?.toString() ?? error.toString(),
      );
    }
  }

  RemoteEntityChange _decodeChange(JsonMap row) {
    final descriptor = _descriptorFor(
      row['entity_type']?.toString() ?? _singleDescriptor.entityType,
    );
    final isRevocation = row['is_revocation'] == null
        ? false
        : _bool(row['is_revocation'], 'is_revocation');
    final fields = isRevocation
        ? <String, Object?>{
            EntityConventions.idFieldName: _map(
              row['record'],
            )[EntityConventions.idColumnName],
          }
        : _decodeRecord(row['record'], descriptor);
    final remoteFields = RemoteEntityFields.decode(
      descriptor,
      fields,
      complete: !isRevocation,
    );
    final serverVersion = parseServerVersion(row['server_version']);
    return RemoteEntityChange(
      identity: remoteFields.identity,
      serverVersion: serverVersion,
      fields: remoteFields,
      serverSequence: parseServerSequence(row['sequence']),
      sourceOperationId: row['operation_id'] == null
          ? null
          : parseSyncOperationId(row['operation_id'].toString()),
      isRevocation: isRevocation,
    );
  }

  @override
  Future<RemoteEntitySnapshot?> fetchSnapshot(
    EntityIdentity<dynamic> identity,
  ) async {
    final accessToken = await _accountAccessToken();
    try {
      final descriptor = _descriptorFor(identity.entityType);
      final response = await _bounded(
        _asAccount(
          _client
              .from(descriptor.tableName)
              .select()
              .eq(EntityConventions.idColumnName, identity.rawId)
              .maybeSingle(),
          accessToken,
        ),
      );
      if (response == null) return null;
      final fields = RemoteEntityFields.decode(
        descriptor,
        _decodeRecord(response, descriptor),
        complete: true,
      );
      return RemoteEntitySnapshot(
        identity: identity,
        serverVersion: parseServerVersion(
          fields[EntityConventions.serverVersionFieldName],
        ),
        fields: fields,
      );
    } on PostgrestException catch (error) {
      throw _mapPostgrestError(error);
    } on FormatException catch (error) {
      throw RejectedSyncException.serverContract(
        code: 'invalid_server_response',
        message: error.message,
      );
    } on ArgumentError catch (error) {
      throw RejectedSyncException.validation(
        code: 'invalid_lookup_identity',
        message: error.message?.toString() ?? error.toString(),
      );
    }
  }

  /// The access token of this graph's own account, read together with the
  /// check that it is still the signed-in one.
  ///
  /// The token is then pinned to the request, so a request already on its way
  /// keeps acting as this account even if another account signs in before it
  /// is sent: a pull never brings another account's rows into this store, and
  /// a push is never judged under another identity.
  Future<String?> _accountAccessToken() async {
    final accountId = _accountId;
    if (accountId == null) return null;
    var session = _client.auth.currentSession;
    if (session != null && session.user.id == accountId && session.isExpired) {
      try {
        await _client.auth.refreshSession();
      } on AuthException catch (error) {
        throw RetryableSyncException(
          code: 'session_refresh_failed',
          message: error.message,
        );
      }
      session = _client.auth.currentSession;
    }
    if (session != null && session.user.id == accountId) {
      return session.accessToken;
    }
    throw RetryableSyncException(
      code: 'account_not_signed_in',
      message: session == null
          ? 'The account is signed out; its work waits for it to sign in.'
          : 'Another account is signed in; this account\'s work waits.',
    );
  }

  /// Sends [request] with [accessToken] instead of whichever account's token
  /// the client holds when the request leaves.
  B _asAccount<B extends PostgrestBuilder<Object?, Object?, Object?>>(
    B request,
    String? accessToken,
  ) => accessToken == null
      ? request
      : request.setHeader('Authorization', 'Bearer $accessToken') as B;

  Future<T> _bounded<T>(Future<T> request) => request.timeout(
    requestTimeout,
    onTimeout: () => throw RetryableSyncException(
      code: 'request_timeout',
      message: 'Supabase did not answer within $requestTimeout.',
    ),
  );

  @override
  Future<void> disposeRemoteChangeSignals() async {
    if (_disposed) return;
    _disposed = true;
    await _client.removeChannel(_channel);
    await _remoteChanges.close();
  }

  /// Pulls replay the row as it was recorded, so a change recorded before a
  /// field was added lacks it. Such a field takes its protocol default, or
  /// null when it may be empty, rather than failing the whole pull.
  JsonMap _decodeRecord(Object? value, EntityDescriptorBase descriptor) {
    final record = _map(value);
    return {
      for (final field in descriptor.fields)
        field.name: record.containsKey(field.columnName)
            ? record[field.columnName]
            : _missingFieldValue(field, descriptor),
    };
  }

  Object? _missingFieldValue(
    EntityFieldDescriptor field,
    EntityDescriptorBase descriptor,
  ) {
    if (field.hasProtocolDefault) return field.protocolDefault;
    if (field.nullable) return null;
    throw FormatException(
      'Supabase ${descriptor.entityType} record is missing '
      '`${field.columnName}`.',
    );
  }

  void _validateEntityType(
    Object? entityType,
    EntityDescriptorBase descriptor,
  ) {
    if (entityType != descriptor.entityType) {
      throw ArgumentError.value(
        entityType,
        'entityType',
        'Expected ${descriptor.entityType}.',
      );
    }
  }

  EntityDescriptorBase _descriptorFor(String entityType) {
    final descriptor = _descriptors[entityType];
    if (descriptor == null) {
      throw FormatException('Unknown entity type `$entityType`.');
    }
    return descriptor;
  }

  EntityDescriptorBase get _singleDescriptor {
    if (_descriptors.length != 1) {
      throw const FormatException(
        'Graph pull rows must include `entity_type`.',
      );
    }
    return _descriptors.values.single;
  }

  void _signalRemoteChange() {
    if (!_disposed) _remoteChanges.add(null);
  }

  RealtimeChannel _subscribeGraph(List<String> tables) {
    var channel = _client.channel('entity-sync:$_pullRpcName');
    for (final table in tables) {
      channel = channel.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: table,
        callback: (_) => _signalRemoteChange(),
      );
    }
    // Changes committed before the channel joins, or while it rejoins after a
    // dropped connection, never arrive as events, so catch up once it is live:
    // when the join succeeds and again when replication reports it is ready.
    channel = channel.onSystemEvents((payload) {
      if (payload is Map &&
          payload['status'] == 'ok' &&
          payload['extension'] == 'postgres_changes') {
        _signalRemoteChange();
      }
    });
    return channel.subscribe((status, _) {
      if (status == RealtimeSubscribeStatus.subscribed) _signalRemoteChange();
    });
  }

  static List<Object?> _list(Object? value) {
    if (value is List) return List<Object?>.from(value);
    throw FormatException('Expected a Supabase array response, got $value.');
  }

  static JsonMap _map(Object? value) {
    if (value is! Map) {
      throw FormatException('Expected a Supabase object response, got $value.');
    }
    final result = <String, Object?>{};
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is! String) {
        throw FormatException('Expected a string object key, got $key.');
      }
      result[key] = entry.value;
    }
    return result;
  }

  static bool _bool(Object? value, String field) {
    if (value is bool) return value;
    throw FormatException('Expected boolean `$field`.', value);
  }

  static SyncBackendException _mapPostgrestError(PostgrestException error) {
    return switch (error.code) {
      // A deterministic conflict uses a PostgREST status code: PostgREST
      // retries `40001` serialization failures itself, indefinitely.
      'PT409' => VersionConflictException(error.message),
      // The target's push guard holds this account's work back for now.
      pushPausedSqlState => RetryableSyncException(
        code: pausedSyncCode,
        message: error.message,
      ),
      // Missing EXECUTE means the request went out without the account's
      // session, which ended mid-request; that is not a verdict on the work.
      '42501' when error.message.startsWith('permission denied for function') =>
        RetryableSyncException(
          code: 'account_not_signed_in',
          message: error.message,
        ),
      '42501' => RejectedSyncException.authorization(
        code: 'authorization_denied',
        message: error.message,
      ),
      'P0001' => RejectedSyncException.serverContract(
        code: 'server_contract_violation',
        message: error.message,
      ),
      'P0002' => RejectedSyncException.notFound(
        code: 'entity_not_found',
        message: error.message,
      ),
      '23503' => RejectedSyncException.relationship(
        code: 'foreign_key_violation',
        message: error.message,
      ),
      '23505' => RejectedSyncException.validation(
        code: 'unique_violation',
        message: error.message,
      ),
      '22023' ||
      '23502' ||
      '23514' ||
      '22P02' => RejectedSyncException.validation(
        code: 'invalid_operation',
        message: error.message,
      ),
      _ => RetryableSyncException(
        code: error.code ?? 'supabase_unavailable',
        message: error.message,
      ),
    };
  }
}
