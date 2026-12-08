/// Flutter lifecycle, Hook bindings, local storage, and typed file routing for
/// generated Nodus entity graphs.
///
/// See the
/// [Flutter integration guide](https://github.com/sidux/nodus/blob/main/doc/capabilities.md#flutter-integration).
library;

export 'nodus.dart';

import 'dart:async';

import 'package:drift/drift.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:go_router/go_router.dart';
import 'package:nodus/nodus.dart';
import 'package:mobx/mobx.dart' hide Listenable;

import 'src/flutter_local_store_stub.dart'
    if (dart.library.io) 'src/flutter_local_store_io.dart'
    if (dart.library.js_interop) 'src/flutter_local_store_web.dart'
    as local_store;

part 'src/file_routes.dart';

/// Opens the durable local database used by a generated account graph.
abstract interface class NodusLocalStore {
  Future<QueryExecutor> open({
    required String packageName,
    required String accountId,
  });

  /// Permanently deletes the account's database, such as after the account
  /// itself is deleted. Its graph must be closed first.
  Future<void> delete({required String packageName, required String accountId});
}

/// Default Flutter storage: one background SQLite database per account, or a
/// browser-persisted WebAssembly SQLite database per account on the web.
///
/// Each store is claimed by one live graph at a time, across the browser
/// tabs of an origin or the Flutter engines of a process; another opener
/// gets [LocalStoreInUseException].
final class ApplicationSupportNodusLocalStore implements NodusLocalStore {
  const ApplicationSupportNodusLocalStore();

  @override
  Future<QueryExecutor> open({
    required String packageName,
    required String accountId,
  }) => local_store.openApplicationSupportNodusStore(
    packageName: packageName,
    accountId: accountId,
  );

  @override
  Future<void> delete({
    required String packageName,
    required String accountId,
  }) => local_store.deleteApplicationSupportNodusStore(
    packageName: packageName,
    accountId: accountId,
  );
}

/// Platform-selected ephemeral executor used by generated demos and tests.
QueryExecutor openNodusInMemoryExecutor() =>
    local_store.openNodusInMemoryExecutor();

/// Publishes only account-entity-graph lifecycle transitions to a subtree.
///
/// Entity and query changes remain direct MobX observations and never rebuild
/// this scope. Applications place one scope above their router, then pages read
/// the ready generated entity graph without a provider or service locator.
final class AccountEntityGraphScope<G, A> extends StatefulWidget {
  const AccountEntityGraphScope({
    required this.session,
    required this.child,
    super.key,
  });

  final AccountEntityGraphSession<G, A> session;
  final Widget child;

  static AccountEntityGraphSessionState<G, A> stateOf<G, A>(
    BuildContext context,
  ) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<
          _AccountEntityGraphInherited<G, A>
        >();
    if (scope == null) {
      throw StateError(
        'No AccountEntityGraphScope<$G, $A> exists above this context.',
      );
    }
    return scope.state;
  }

  /// Reads the account session for an imperative callback without subscribing
  /// the caller to lifecycle transitions.
  ///
  /// Use [stateOf] while rendering lifecycle UI. Commands use this accessor and
  /// [AccountEntityGraphSession.withReadyEntityGraph] so an account switch
  /// cannot close the generated entity graph during the command.
  static AccountEntityGraphSession<G, A> sessionOf<G, A>(BuildContext context) {
    final scope = context
        .getInheritedWidgetOfExactType<_AccountEntityGraphInherited<G, A>>();
    if (scope == null) {
      throw StateError(
        'No AccountEntityGraphScope<$G, $A> exists above this context.',
      );
    }
    return scope.session;
  }

  static AccountEntityGraphReady<G, A>? maybeReadyOf<G, A>(
    BuildContext context,
  ) {
    final state = context
        .dependOnInheritedWidgetOfExactType<
          _AccountEntityGraphInherited<G, A>
        >()
        ?.state;
    return state is AccountEntityGraphReady<G, A> ? state : null;
  }

  @override
  State<AccountEntityGraphScope<G, A>> createState() =>
      _AccountEntityGraphScopeState<G, A>();
}

/// Reports an entity field read by a widget build that MobX does not track.
///
/// The widget would keep showing the old value until something else rebuilds
/// it. Read the field inside an `Observer`, a `StatelessObserverWidget`, or
/// another MobX-observing widget instead.
void _reportUnobservedBuildRead(String entityType, String field) {
  if (!WidgetsBinding.instance.buildOwner!.debugBuilding) return;
  if (mainContext.isComputingDerivation()) return;
  FlutterError.reportError(
    FlutterErrorDetails(
      exception: FlutterError.fromParts([
        ErrorSummary(
          'A widget build read $entityType.$field without observing it.',
        ),
        ErrorDescription(
          'The widget will not rebuild when $entityType.$field changes.',
        ),
        ErrorHint(
          'Read it inside an Observer or a MobX-observing widget such as '
          'StatelessObserverWidget.',
        ),
      ]),
      stack: StackTrace.current,
      library: 'nodus',
    ),
  );
}

final class _AccountEntityGraphScopeState<G, A>
    extends State<AccountEntityGraphScope<G, A>> {
  late AccountEntityGraphSessionState<G, A> _state;
  StreamSubscription<AccountEntityGraphSessionState<G, A>>? _subscription;

  @override
  void initState() {
    super.initState();
    assert(() {
      debugEntityFieldReadCheck ??= _reportUnobservedBuildRead;
      return true;
    }());
    _bind();
  }

  @override
  void didUpdateWidget(AccountEntityGraphScope<G, A> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) _bind();
  }

  void _bind() {
    _subscription?.cancel();
    _state = widget.session.state;
    _subscription = widget.session.changes.listen((state) {
      if (mounted) setState(() => _state = state);
    });
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _AccountEntityGraphInherited<G, A>(
    session: widget.session,
    state: _state,
    child: widget.child,
  );
}

final class _AccountEntityGraphInherited<G, A> extends InheritedWidget {
  const _AccountEntityGraphInherited({
    required this.session,
    required this.state,
    required super.child,
  });

  final AccountEntityGraphSession<G, A> session;
  final AccountEntityGraphSessionState<G, A> state;

  @override
  bool updateShouldNotify(_AccountEntityGraphInherited<G, A> oldWidget) =>
      !identical(session, oldWidget.session) ||
      !identical(state, oldWidget.state);
}

/// Acquires one value-cached query lease and releases it with the widget.
///
/// Put every value that changes the query specification in [keys]. Entity
/// fields and predicates are generated/value-based, so feature widgets only
/// declare business selection criteria. Set [loadAllPages] only for a bounded
/// selector or other UI that requires the complete result; failures remain in
/// typed query state until a refresh or invalidation.
LocalEntityQuery<E> useEntityQuery<E>(
  LocalEntityQuery<E> Function() acquire, {
  List<Object?> keys = const [],
  bool loadAllPages = false,
}) {
  final query = useMemoized(acquire, keys);
  useEffect(() => query.dispose, [query]);
  _useCompleteEntityQuery(query, loadAllPages: loadAllPages);
  return query;
}

/// Acquires one generated domain-named list and releases it with the widget.
///
/// Use this with generated constructors such as `TaskList.forOwner(...)` or
/// inverse accessors such as `goal.tasks(entityGraph)`. It has the same paging
/// and exhaustive-loading semantics as [useEntityQuery] without exposing generic
/// predicate construction at ordinary feature call sites.
L useEntityList<E, L extends EntityList<E>>(
  L Function() acquire, {
  List<Object?> keys = const [],
  bool loadAllPages = false,
}) {
  final list = useMemoized(acquire, keys);
  useEffect(() => list.dispose, [list]);
  _useCompleteEntityQuery(list.query, loadAllPages: loadAllPages);
  return list;
}

/// Acquires one generated exact unique-index lookup and releases it with the
/// widget. The selected entity remains one stable MobX identity for the whole
/// widget lifetime; no provider or detached view-model copy is introduced.
L useEntityLookup<E, L extends EntityLookup<E>>(
  L Function() acquire, {
  List<Object?> keys = const [],
}) {
  final lookup = useMemoized(acquire, keys);
  useEffect(() => lookup.dispose, [lookup]);
  _useCompleteEntityQuery(lookup.query, loadAllPages: false);
  return lookup;
}

/// Acquires one generated existence selection and releases it with the widget.
EntityExistence<E> useEntityExistence<E>(
  EntityExistence<E> Function() acquire, {
  List<Object?> keys = const [],
}) {
  final existence = useMemoized(acquire, keys);
  useEffect(() => existence.dispose, [existence]);
  _useCompleteEntityQuery(existence.query, loadAllPages: false);
  return existence;
}

/// Acquires one generated ordered-first selection and releases it with the
/// widget.
EntityFirst<E> useEntityFirst<E>(
  EntityFirst<E> Function() acquire, {
  List<Object?> keys = const [],
}) {
  final first = useMemoized(acquire, keys);
  useEffect(() => first.dispose, [first]);
  _useCompleteEntityQuery(first.query, loadAllPages: false);
  return first;
}

/// A query lease and its current state observed by a Flutter Hook.
///
/// This removes the otherwise repetitive `Observer` wrapper while preserving
/// the query's MobX state as the only source of truth.
final class ObservedEntityQuery<E> {
  const ObservedEntityQuery(this.query, this.state);

  final LocalEntityQuery<E> query;
  final EntityQueryState<E> state;

  /// Whether the items are loaded for the query's current selection.
  ///
  /// False during the first load and while a replaced selection is still
  /// presented as stale data. Presentation that reacts to a value changing,
  /// such as a delay or an animation, must treat only changes between settled
  /// states as changes: anything else is data arriving, not the user acting.
  bool get isSettled => !state.isInitialLoading && !state.isRefreshing;

  Future<void> refresh() => query.refresh();

  Future<void> loadNextPage() => query.loadNextPage();

  Widget when({
    required Widget Function() loading,
    required Widget Function() empty,
    required Widget Function(
      List<E> items, {
      required bool hasMore,
      required bool refreshing,
      Object? refreshError,
    })
    data,
    required Widget Function(Object error, Future<void> Function() retry)
    failure,
    Widget Function()? disposed,
    bool automaticPaging = true,
    double pagingPreloadExtent = EntityQueryPagingBoundary.defaultPreloadExtent,
    Axis pagingAxis = Axis.vertical,
  }) {
    final child = switch (state) {
      EntityQueryInitialLoading<E>() => loading(),
      EntityQueryEmpty<E>() => empty(),
      EntityQueryData<E>(:final items, :final hasMore) => data(
        items,
        hasMore: hasMore,
        refreshing: false,
      ),
      EntityQueryStaleData<E>(:final items, :final hasMore) => data(
        items,
        hasMore: hasMore,
        refreshing: true,
      ),
      EntityQueryFailure<E>(:final error, :final items, :final hasMore) =>
        items.isEmpty
            ? failure(error, query.refresh)
            : data(
                items,
                hasMore: hasMore,
                refreshing: false,
                refreshError: error,
              ),
      EntityQueryDisposed<E>() => disposed?.call() ?? const SizedBox.shrink(),
    };
    if (!automaticPaging || state.items.isEmpty) return child;
    return EntityQueryPagingBoundary(
      queries: [query],
      preloadExtent: pagingPreloadExtent,
      axis: pagingAxis,
      child: child,
    );
  }

  /// Adds automatic paging when this query is rendered without [when].
  Widget pagingBoundary({
    required Widget child,
    double preloadExtent = EntityQueryPagingBoundary.defaultPreloadExtent,
    Axis axis = Axis.vertical,
  }) => EntityQueryPagingBoundary(
    queries: [query],
    preloadExtent: preloadExtent,
    axis: axis,
    child: child,
  );
}

/// One lifecycle summary for several independently typed observed queries.
///
/// Items remain on their concrete [ObservedEntityQuery] values; this group owns
/// only shared loading, refresh, and failure presentation so screens do not
/// rebuild a parallel state model or hand-fold the same sealed states.
final class ObservedEntityQueryGroup {
  ObservedEntityQueryGroup(
    Iterable<ObservedEntityQuery<dynamic>> queries, {
    bool hasSettled = true,
  }) : queries = List.unmodifiable(queries),
       _hasSettled = hasSettled;

  final List<ObservedEntityQuery<dynamic>> queries;
  final bool _hasSettled;

  /// Whether the group has no consistent content to show yet.
  ///
  /// A group from [useObservedEntityQueryGroup] stays loading until all its
  /// queries have settled together once, so stale data from a query keyed on
  /// another's results is never shown as the first content.
  bool get isInitialLoading =>
      queries.any((query) => query.state.isInitialLoading) ||
      (!_hasSettled && !isSettled);

  bool get isRefreshing => queries.any((query) => query.state.isRefreshing);

  /// Whether every query is [ObservedEntityQuery.isSettled], so values derived
  /// from several of them, including from a query keyed on another's results,
  /// are consistent with each other.
  bool get isSettled => queries.every((query) => query.isSettled);

  Object? get failure {
    for (final query in queries) {
      final error = query.state.blockingError;
      if (error != null) return error;
    }
    return null;
  }

  Object? get refreshError {
    for (final query in queries) {
      final error = query.state.refreshError;
      if (error != null) return error;
    }
    return null;
  }

  Future<void> refresh() =>
      Future.wait([for (final query in queries) query.refresh()]);

  Widget when({
    required Widget Function() loading,
    required Widget Function(
      bool refreshing,
      Object? refreshError,
      Future<void> Function() refresh,
    )
    data,
    required Widget Function(Object error, Future<void> Function() retry)
    failure,
    bool automaticPaging = true,
    double pagingPreloadExtent = EntityQueryPagingBoundary.defaultPreloadExtent,
    Axis pagingAxis = Axis.vertical,
  }) {
    final blockingFailure = this.failure;
    if (blockingFailure != null) return failure(blockingFailure, refresh);
    if (isInitialLoading) return loading();
    final child = data(isRefreshing, refreshError, refresh);
    if (!automaticPaging ||
        queries.every((query) => query.state.items.isEmpty)) {
      return child;
    }
    return pagingBoundary(
      child: child,
      preloadExtent: pagingPreloadExtent,
      axis: pagingAxis,
    );
  }

  /// Adds one automatic paging boundary for every query in this projection.
  Widget pagingBoundary({
    required Widget child,
    double preloadExtent = EntityQueryPagingBoundary.defaultPreloadExtent,
    Axis axis = Axis.vertical,
  }) => EntityQueryPagingBoundary(
    queries: [for (final observed in queries) observed.query],
    preloadExtent: preloadExtent,
    axis: axis,
    child: child,
  );
}

/// Automatically extends entity queries as a descendant scroll view nears its
/// end.
///
/// [ObservedEntityQuery.when] and [ObservedEntityQueryGroup.when] install this
/// boundary by default. Use it directly only when a screen reads observed state
/// manually. Scroll controllers remain presentation-local and Nodus keeps
/// paging, request coalescing, and query failure state in the query runtime.
final class EntityQueryPagingBoundary extends StatefulWidget {
  EntityQueryPagingBoundary({
    required Iterable<LocalEntityQuery<dynamic>> queries,
    required this.child,
    this.preloadExtent = defaultPreloadExtent,
    this.axis = Axis.vertical,
    super.key,
  }) : assert(preloadExtent >= 0),
       queries = List.unmodifiable(queries);

  static const double defaultPreloadExtent = 320;

  final List<LocalEntityQuery<dynamic>> queries;
  final Widget child;
  final double preloadExtent;
  final Axis axis;

  @override
  State<EntityQueryPagingBoundary> createState() =>
      _EntityQueryPagingBoundaryState();
}

final class _EntityQueryPagingBoundaryState
    extends State<EntityQueryPagingBoundary> {
  final Set<LocalEntityQuery<dynamic>> _loading = {};
  BuildContext? _scrollContext;
  ScrollMetrics? _pendingMetrics;
  bool _metricsCheckScheduled = false;

  bool _onScroll(ScrollNotification notification) {
    _scrollContext = notification.context;
    _scheduleMaybeLoad(notification.metrics);
    return false;
  }

  bool _onMetrics(ScrollMetricsNotification notification) {
    _scrollContext = notification.context;
    _scheduleMaybeLoad(notification.metrics);
    return false;
  }

  void _scheduleMaybeLoad(ScrollMetrics metrics) {
    // A matching-axis list may sit inside a cross-axis PageView/TabBarView,
    // which increases notification depth before it reaches this boundary.
    // Axis filtering keeps the surrounding pager from activating the query.
    if (metrics.axis != widget.axis) return;
    _pendingMetrics = metrics;
    if (_metricsCheckScheduled) return;
    _metricsCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _metricsCheckScheduled = false;
      if (!mounted) return;
      final latestMetrics = _pendingMetrics;
      _pendingMetrics = null;
      if (latestMetrics != null) _maybeLoad(latestMetrics);
    });
  }

  void _maybeLoad(ScrollMetrics metrics) {
    if (!metrics.hasContentDimensions ||
        metrics.extentAfter > widget.preloadExtent) {
      return;
    }
    for (final query in widget.queries) {
      final state = query.state.value;
      if (!state.hasMore ||
          state is EntityQueryFailure<dynamic> ||
          !_loading.add(query)) {
        continue;
      }
      unawaited(_loadNextPage(query));
    }
  }

  Future<void> _loadNextPage(LocalEntityQuery<dynamic> query) async {
    try {
      await query.loadNextPage();
      _recheckAfterLayout();
    } on Object {
      // The query publishes the failure through its typed observable state.
    } finally {
      _loading.remove(query);
    }
  }

  /// A page the screen filters out entirely leaves its layout unchanged, so no
  /// new metrics arrive; the scroll position is read again once laid out.
  void _recheckAfterLayout() {
    if (!mounted) return;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        final scrollContext = _scrollContext;
        if (!mounted || scrollContext == null || !scrollContext.mounted) {
          return;
        }
        final position = Scrollable.maybeOf(scrollContext)?.position;
        if (position != null && position.axis == widget.axis) {
          _maybeLoad(position);
        }
      })
      ..ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: _onMetrics,
        child: NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: widget.child,
        ),
      );
}

/// Groups observed queries for one widget's loading, failure, and refresh.
///
/// Until every query has settled in the same build, the group reports initial
/// loading, so chained queries (one keyed on another's results) show their
/// first content only once it is consistent. After that, a replaced selection
/// shows as refreshing stale data, as for a single list.
ObservedEntityQueryGroup useObservedEntityQueryGroup(
  Iterable<ObservedEntityQuery<dynamic>> queries,
) {
  final hasSettled = useRef(false);
  final group = ObservedEntityQueryGroup(queries, hasSettled: hasSettled.value);
  if (group.isSettled) hasSettled.value = true;
  return group;
}

ObservedEntityQuery<E> useObservedEntityQuery<E>(
  LocalEntityQuery<E> Function() acquire, {
  List<Object?> keys = const [],
  bool loadAllPages = false,
}) {
  final query = useEntityQuery(acquire, keys: keys, loadAllPages: loadAllPages);
  return _useObservedEntityQuery(query);
}

/// Acquires and observes a generated list for the widget lifetime.
///
/// When [keys] change, such as for a new filter, the previous list stays
/// leased and is presented as refreshing data until its replacement settles,
/// so the screen never falls back to its first-load placeholder in between.
/// With [loadAllPages], the replacement settles once its last page has
/// loaded, so its results never show page by page.
ObservedEntityQuery<E> useObservedEntityList<E>(
  EntityList<E> Function() acquire, {
  List<Object?> keys = const [],
  bool loadAllPages = false,
}) {
  final list = useMemoized(acquire, keys);
  final shown = useRef<EntityList<E>?>(null);
  final replaced = useRef<EntityList<E>?>(null);
  bool loading(EntityQueryState<E> state) =>
      state is EntityQueryInitialLoading<E> ||
      (loadAllPages && state.hasMore && state is! EntityQueryFailure<E>);
  if (!identical(shown.value, list)) {
    final previous = shown.value;
    shown.value = list;
    if (previous != null) {
      final state = previous.query.state.value;
      // A list still loading in place of a replaced one was never shown, so
      // the replaced one goes on standing in for it.
      if (state is EntityQueryInitialLoading<E> ||
          (replaced.value != null && loading(state))) {
        _releaseAfterFrame(previous);
      } else {
        if (replaced.value case final older?) _releaseAfterFrame(older);
        replaced.value = previous;
      }
    }
  }
  useEffect(
    () => () {
      replaced.value?.dispose();
      shown.value?.dispose();
    },
    const [],
  );
  _useCompleteEntityQuery(list.query, loadAllPages: loadAllPages);
  final observed = _useObservedEntityQuery(list.query);
  final previous = replaced.value;
  if (previous == null) return observed;
  if (!loading(observed.state)) {
    replaced.value = null;
    _releaseAfterFrame(previous);
    return observed;
  }
  return ObservedEntityQuery(
    list.query,
    EntityQueryStaleData(
      items: previous.query.state.value.items,
      hasMore: false,
    ),
  );
}

/// Releases [list] once the frame that stopped showing it is built.
void _releaseAfterFrame(EntityList<dynamic> list) =>
    WidgetsBinding.instance.addPostFrameCallback((_) => list.dispose());

/// A lease-owning exact lookup and its current state observed by a Flutter Hook.
///
/// Unlike [ObservedEntityQuery], the data branch exposes exactly one entity and
/// does not leak list or pagination mechanics into a zero-or-one selection.
final class ObservedEntityLookup<E extends Object> {
  const ObservedEntityLookup(this.lookup, this.state);

  final EntityLookup<E> lookup;
  final EntityQueryState<E> state;

  E? get value => lookup.value;

  /// This selection as a query, to join an [ObservedEntityQueryGroup].
  ObservedEntityQuery<E> get asQuery =>
      ObservedEntityQuery(lookup.query, state);

  Future<void> refresh() => lookup.query.refresh();

  Widget when({
    required Widget Function() loading,
    required Widget Function() empty,
    required Widget Function(
      E entity, {
      required bool refreshing,
      Object? refreshError,
    })
    data,
    required Widget Function(Object error, Future<void> Function() retry)
    failure,
    Widget Function()? disposed,
  }) => switch (state) {
    EntityQueryInitialLoading<E>() => loading(),
    EntityQueryEmpty<E>() => empty(),
    EntityQueryData<E>() => data(value!, refreshing: false),
    EntityQueryStaleData<E>() => data(value!, refreshing: true),
    EntityQueryFailure<E>(:final error, :final items) =>
      items.isEmpty
          ? failure(error, lookup.query.refresh)
          : data(value!, refreshing: false, refreshError: error),
    EntityQueryDisposed<E>() => disposed?.call() ?? const SizedBox.shrink(),
  };
}

/// An observed yes/no existence selection without leaking list mechanics.
final class ObservedEntityExistence<E> {
  const ObservedEntityExistence(this.existence, this.state);

  final EntityExistence<E> existence;
  final EntityQueryState<E> state;

  bool get value => existence.value;

  /// This selection as a query, to join an [ObservedEntityQueryGroup].
  ObservedEntityQuery<E> get asQuery =>
      ObservedEntityQuery(existence.query, state);
  bool get loading => state is EntityQueryInitialLoading<E>;
  Object? get error => switch (state) {
    EntityQueryFailure<E>(:final error) => error,
    _ => null,
  };

  Future<void> refresh() => existence.query.refresh();
}

/// Acquires and observes an existence query for the widget lifetime.
ObservedEntityExistence<E> useObservedEntityExistence<E>(
  EntityExistence<E> Function() acquire, {
  List<Object?> keys = const [],
}) {
  final existence = useEntityExistence(acquire, keys: keys);
  final observed = _useObservedEntityQuery(existence.query);
  return ObservedEntityExistence(existence, observed.state);
}

/// An observed deterministic first entity without a uniqueness claim.
final class ObservedEntityFirst<E> {
  const ObservedEntityFirst(this.first, this.state);

  final EntityFirst<E> first;
  final EntityQueryState<E> state;

  E? get value => first.value;

  /// This selection as a query, to join an [ObservedEntityQueryGroup].
  ObservedEntityQuery<E> get asQuery => ObservedEntityQuery(first.query, state);
  bool get loading => state is EntityQueryInitialLoading<E>;
  Object? get error => switch (state) {
    EntityQueryFailure<E>(:final error) => error,
    _ => null,
  };

  Future<void> refresh() => first.query.refresh();
}

/// Acquires and observes an explicitly ordered first-row query.
ObservedEntityFirst<E> useObservedEntityFirst<E>(
  EntityFirst<E> Function() acquire, {
  List<Object?> keys = const [],
}) {
  final first = useEntityFirst(acquire, keys: keys);
  final observed = _useObservedEntityQuery(first.query);
  return ObservedEntityFirst(first, observed.state);
}

/// Acquires and observes one exact zero-or-one lookup for the widget lifetime.
ObservedEntityLookup<E> useObservedEntityLookup<E extends Object>(
  EntityLookup<E> Function() acquire, {
  List<Object?> keys = const [],
}) {
  final lookup = useEntityLookup<E, EntityLookup<E>>(acquire, keys: keys);
  final observed = _useObservedEntityQuery(lookup.query);
  return ObservedEntityLookup(lookup, observed.state);
}

/// Returns [read]'s result and rebuilds the widget when any MobX value it
/// reads changes.
///
/// Use it for a narrow value, such as a synchronous lookup on a bounded set or
/// an application observable, instead of copying that value into widget
/// state. The hook owns only the reaction, which it disposes with the widget.
T useObserved<T>(T Function() read, {List<Object?> keys = const []}) {
  final currentRead = useMemoized(() => read, keys);
  final rebuild = useState(0);
  useEffect(() {
    var initial = true;
    final disposeReaction = autorun((_) {
      currentRead();
      if (initial) {
        initial = false;
      } else {
        rebuild.value++;
      }
    });
    return disposeReaction.call;
  }, [currentRead]);
  rebuild.value;
  // The reaction above tracks these reads; this one only returns the value.
  return readEntitySnapshot(currentRead);
}

ObservedEntityQuery<E> _useObservedEntityQuery<E>(LocalEntityQuery<E> query) =>
    ObservedEntityQuery(
      query,
      useObserved(() => query.state.value, keys: [query]),
    );

/// Owns one generated draft for exactly the lifetime of the Hook widget.
D useEntityMutationDraft<E, D extends EntityMutationDraft<E>>(
  D Function() create, {
  List<Object?> keys = const [],
}) {
  final draft = useMemoized(create, keys);
  useEffect(
    () => () {
      if (!draft.isConsumed) draft.discard();
    },
    [draft],
  );
  return draft;
}

/// Owns an asynchronously loaded generated draft for the widget lifetime.
///
/// Aggregate edit drafts load their bounded child collections before they can
/// be exposed. This hook keeps that asynchronous acquisition and disposal as
/// generic Nodus lifecycle instead of forcing every form to repeat mounted
/// checks, stale-draft handling, and unconsumed-tree cleanup.
AsyncSnapshot<D>
useAsyncEntityMutationDraft<E, D extends EntityMutationDraft<E>>(
  Future<D> Function() create, {
  List<Object?> keys = const [],
  bool preserveState = false,
}) {
  final future = useMemoized(create, keys);
  final snapshot = useFuture(future, preserveState: preserveState);
  useEffect(() {
    var active = true;
    D? owned;
    future.then<void>((draft) {
      if (active) {
        owned = draft;
      } else if (!draft.isConsumed) {
        draft.discard();
      }
    }, onError: (_) {});
    return () {
      active = false;
      final draft = owned;
      if (draft != null && !draft.isConsumed) draft.discard();
    };
  }, [future]);
  return snapshot;
}

/// A text controller that writes directly into one generated draft field.
TextEditingController useEntityDraftTextField(
  EntityDraftField<String> field, {
  String Function(String value)? normalize,
}) {
  final controller = useTextEditingController(text: field.valueOrNull ?? '');
  useEffect(() {
    void updateDraft() {
      field.value = normalize?.call(controller.text) ?? controller.text;
    }

    controller.addListener(updateDraft);
    updateDraft();
    return () => controller.removeListener(updateDraft);
  }, [controller, field, normalize]);
  return controller;
}

TextEditingController useEntityDraftNullableTextField(
  EntityDraftField<String?> field, {
  String? Function(String value)? normalize,
}) {
  final controller = useTextEditingController(text: field.valueOrNull ?? '');
  useEffect(() {
    void updateDraft() {
      field.value = normalize?.call(controller.text) ?? controller.text;
    }

    controller.addListener(updateDraft);
    updateDraft();
    return () => controller.removeListener(updateDraft);
  }, [controller, field, normalize]);
  return controller;
}

/// Hook-owned binding for non-text draft values such as enums and dates.
final class EntityDraftValueBinding<T> {
  const EntityDraftValueBinding({required this.value, required this.set});

  final T value;
  final ValueChanged<T> set;
}

EntityDraftValueBinding<T> useEntityDraftValue<T>(EntityDraftField<T> field) {
  final state = useState(field.value);
  return EntityDraftValueBinding(
    value: state.value,
    set: (value) {
      field.value = value;
      state.value = value;
    },
  );
}

/// Hook-owned busy/error state for entity actions.
final class EntityActionBinding {
  const EntityActionBinding._({
    required this.isRunning,
    required this.error,
    required Future<void> Function(Future<void> Function()) run,
    required VoidCallback clearError,
  }) : _run = run,
       _clearError = clearError;

  final bool isRunning;
  final Object? error;
  final Future<void> Function(Future<void> Function()) _run;
  final VoidCallback _clearError;

  Future<void> run(Future<void> Function() action) => _run(action);

  void clearError() => _clearError();
}

EntityActionBinding useEntityAction({ValueChanged<Object>? onError}) {
  final running = useState(false);
  final error = useState<Object?>(null);
  final errorHandler = useRef(onError)..value = onError;

  Future<void> run(Future<void> Function() action) async {
    if (running.value) return;
    running.value = true;
    error.value = null;
    try {
      await action();
    } on Object catch (caught) {
      error.value = caught;
      errorHandler.value?.call(caught);
    } finally {
      running.value = false;
    }
  }

  return EntityActionBinding._(
    isRunning: running.value,
    error: error.value,
    run: run,
    clearError: () => error.value = null,
  );
}

void _useCompleteEntityQuery<E>(
  LocalEntityQuery<E> query, {
  required bool loadAllPages,
}) {
  useEffect(() {
    if (!loadAllPages) return null;
    var disposed = false;
    var loading = false;

    Future<void> loadRemainingPages() async {
      if (disposed || loading || !query.hasMore) return;
      loading = true;
      try {
        await query.loadAll();
      } on Object {
        // The query publishes its typed failure state for the widget.
      } finally {
        loading = false;
      }
    }

    final disposeReaction = autorun((_) {
      final state = query.state.value;
      if (state.hasMore) {
        // Let the controller finish publishing and tracking its active page
        // before exhaustive loading observes it.
        unawaited(Future<void>.microtask(loadRemainingPages));
      }
    });
    return () {
      disposed = true;
      disposeReaction();
    };
  }, [query, loadAllPages]);
}

/// Loads the next query page shortly before a scroll view reaches its end.
ScrollController useEntityQueryScrollController<E>(
  LocalEntityQuery<E> query, {
  double preloadExtent = 320,
}) {
  final controller = useScrollController();
  useEffect(() {
    void loadNextPage() {
      if (!controller.hasClients || !query.hasMore) return;
      if (controller.position.extentAfter <= preloadExtent) {
        unawaited(query.loadNextPage());
      }
    }

    controller.addListener(loadNextPage);
    return () => controller.removeListener(loadNextPage);
  }, [controller, query, preloadExtent]);
  return controller;
}

/// Loads the next page of a generated domain-named list near the scroll end.
ScrollController useEntityListScrollController<E>(
  EntityList<E> list, {
  double preloadExtent = 320,
}) => useEntityQueryScrollController(list.query, preloadExtent: preloadExtent);
