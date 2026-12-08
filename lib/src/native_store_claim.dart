import 'dart:async';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:nodus/nodus.dart' show LocalStoreInUseException;

/// How long a claimant waits for the registered owner of a native store to
/// answer before it treats that owner as gone.
///
/// The owner answers from its event loop, so it stays silent this long only
/// when its isolate ended without releasing the store (an engine torn down,
/// or a hot restart), or when its event loop is blocked for as long, such as
/// while paused in a debugger.
const nativeStoreOwnerAnswerTimeout = Duration(seconds: 2);

/// Claims the SQLite store at [storePath] for one entity graph of this
/// process.
///
/// Every Flutter engine of a process (the application's own, and those
/// started in the background for a home screen widget, a push message, or a
/// scheduled task) runs its isolates in the same Dart VM, which keeps one
/// [IsolateNameServer] for all of them. The claim registers a port under a
/// name derived from [storePath]. Registration is atomic, so one isolate
/// holds the name until it calls [NativeStoreClaim.release].
///
/// When another live isolate holds the store, this throws
/// [LocalStoreInUseException]. Its `requestRelease` makes the owner call the
/// [onReleaseRequested] handler it claimed with, and its `available`
/// completes when the owner releases the store or its isolate ends.
///
/// An isolate that ended without releasing leaves its name registered. An
/// owner that does not answer within [ownerAnswerTimeout] is treated as gone
/// and its registration is replaced, unless it changed in the meantime.
/// Other processes cannot see the claim.
Future<NativeStoreClaim> claimNativeStore(
  String storePath, {
  void Function()? onReleaseRequested,
  Duration ownerAnswerTimeout = nativeStoreOwnerAnswerTimeout,
}) async {
  final claim = NativeStoreClaim._('nodus:$storePath', onReleaseRequested);
  try {
    while (!claim._register()) {
      final owner = IsolateNameServer.lookupPortByName(claim._name);
      // Released since the registration failed: claim it again.
      if (owner == null) continue;
      final watch = await _OwnerWatch.start(owner, ownerAnswerTimeout);
      if (watch != null) {
        throw LocalStoreInUseException(
          storePath,
          available: watch.released,
          requestRelease: () => owner.send(_releaseRequest),
        );
      }
      if (await _replaceSilentOwner(claim, owner, ownerAnswerTimeout)) break;
    }
    return claim;
  } catch (_) {
    claim.release();
    rethrow;
  }
}

/// One isolate's hold on a native store, from [claimNativeStore].
///
/// Its port answers claimants: a watch request is answered with this
/// isolate's control port and remembered, so the claimant hears when the
/// store is released; a release request calls the claim's handler.
final class NativeStoreClaim {
  // The claim alone does not keep its isolate alive: an isolate that ends
  // while holding it is found silent and replaced.
  NativeStoreClaim._(this._name, this._onReleaseRequested) {
    _port = RawReceivePort(_receive, 'nodus store claim')
      ..keepIsolateAlive = false;
  }

  final String _name;
  final void Function()? _onReleaseRequested;
  late final RawReceivePort _port;
  final List<SendPort> _watchers = [];
  bool _registered = false;
  bool _released = false;

  SendPort get _sendPort => _port.sendPort;

  bool _register() =>
      _registered = IsolateNameServer.registerPortWithName(_sendPort, _name);

  void _receive(Object? message) {
    switch (message) {
      case [_watchRequest, final SendPort watcher]:
        _watchers.add(watcher);
        watcher.send([_ownedReply, Isolate.current.controlPort]);
      case _releaseRequest when _registered:
        _onReleaseRequested?.call();
    }
  }

  /// Unregisters the claim and tells every waiting claimant the store is
  /// free. Calling it again does nothing.
  void release() {
    if (_released) return;
    _released = true;
    if (_registered) _removeIfStill(_name, _sendPort);
    for (final watcher in _watchers) {
      watcher.send(_releasedReply);
    }
    _port.close();
  }
}

/// Replaces [silent]'s registration of [claim]'s name with [claim]'s own.
///
/// Returns false, leaving the registration alone, when it no longer belongs
/// to [silent] because a release or another takeover got there first.
/// Takeovers of one store take turns through a guard name, so no other
/// takeover can replace the registration between this comparison and the
/// removal.
Future<bool> _replaceSilentOwner(
  NativeStoreClaim claim,
  SendPort silent,
  Duration answerTimeout,
) async {
  final guard = '${claim._name}:takeover';
  while (!IsolateNameServer.registerPortWithName(claim._sendPort, guard)) {
    final holder = IsolateNameServer.lookupPortByName(guard);
    if (holder == null) continue;
    // A takeover holds the guard only within one synchronous step, so a
    // holder that does not answer ended in the middle of it.
    final watch = await _OwnerWatch.start(holder, answerTimeout);
    if (watch != null) {
      watch._close();
      return false;
    }
    _removeIfStill(guard, holder);
  }
  try {
    if (IsolateNameServer.lookupPortByName(claim._name) != silent) {
      return false;
    }
    IsolateNameServer.removePortNameMapping(claim._name);
    return claim._register();
  } finally {
    IsolateNameServer.removePortNameMapping(guard);
  }
}

void _removeIfStill(String name, SendPort port) {
  if (IsolateNameServer.lookupPortByName(name) == port) {
    IsolateNameServer.removePortNameMapping(name);
  }
}

/// Follows the registered owner of a store until it lets the store go.
final class _OwnerWatch {
  // The port keeps a waiting isolate alive, like any pending reply would.
  _OwnerWatch._(this._answerTimeout) {
    _port = RawReceivePort(_receive, 'nodus store watch');
  }

  final Duration _answerTimeout;
  late final RawReceivePort _port;
  final Completer<bool> _answered = Completer();
  final Completer<void> _released = Completer();
  Isolate? _ownerIsolate;
  Timer? _timer;

  /// Asks [owner] to report when it releases the store, or returns null
  /// when it does not answer within [answerTimeout].
  static Future<_OwnerWatch?> start(
    SendPort owner,
    Duration answerTimeout,
  ) async {
    final watch = _OwnerWatch._(answerTimeout);
    watch._timer = Timer(answerTimeout, watch._close);
    owner.send([_watchRequest, watch._port.sendPort]);
    return await watch._answered.future ? watch : null;
  }

  /// Completes once the owner releases the store or its isolate ends.
  Future<void> get released => _released.future;

  void _receive(Object? message) {
    switch (message) {
      case [_ownedReply, final SendPort ownerControlPort]:
        _timer?.cancel();
        // The owner may end before its exit listener is in place. Control
        // messages are handled in order, so the ping is answered only once
        // the listener is in place, and an unanswered ping means the owner
        // has already ended.
        _ownerIsolate = Isolate(ownerControlPort)
          ..addOnExitListener(_port.sendPort, response: _endedReply)
          ..ping(_port.sendPort, response: _aliveReply);
        _timer = Timer(_answerTimeout, _close);
        _answered.complete(true);
      case _aliveReply:
        _timer?.cancel();
      case _releasedReply || _endedReply:
        _close();
    }
  }

  void _close() {
    _timer?.cancel();
    _ownerIsolate?.removeOnExitListener(_port.sendPort);
    _port.close();
    if (!_answered.isCompleted) _answered.complete(false);
    if (!_released.isCompleted) _released.complete();
  }
}

// Messages between claimants and owners. Engines of one process run in
// separate isolate groups, so messages are limited to strings, lists, and
// ports.
const _watchRequest = 'watch';
const _releaseRequest = 'release';
const _ownedReply = 'owned';
const _releasedReply = 'released';
const _endedReply = 'ended';
const _aliveReply = 'alive';
