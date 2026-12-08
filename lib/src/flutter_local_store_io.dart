import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:nodus/nodus.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../nodus_sqlite.dart';
import 'native_store_claim.dart';
import 'release_claim_on_close.dart';

/// Opens one SQLite database per account in the application support
/// directory, on a background isolate.
///
/// Every Flutter engine of the process reaches the same file: the
/// application's own, and those started in the background for a home screen
/// widget, a push message, or a scheduled task. So the store is claimed
/// through the isolate name server those engines share before it opens, and
/// released when the executor closes (see [claimNativeStore]). A second
/// claimant fails with [LocalStoreInUseException] instead of opening an
/// incoherent second graph; its [LocalStoreInUseException.requestRelease]
/// reaches the handler the owning session installed in
/// [LocalStoreReleaseRequests].
Future<QueryExecutor> openApplicationSupportNodusStore({
  required String packageName,
  required String accountId,
}) async {
  final file = await _storeFile(packageName, accountId);
  final claim = await claimNativeStore(
    file.path,
    onReleaseRequested: LocalStoreReleaseRequests.current,
  );
  try {
    await file.parent.create(recursive: true);
    return NativeDatabase.createInBackground(
      file,
      setup: installNodusSqlFunctions,
    ).interceptWith(ReleaseClaimOnClose(claim.release));
  } catch (_) {
    claim.release();
    rethrow;
  }
}

/// Deletes the account's database and its journals.
///
/// The store is claimed for the deletion like an open, so it never deletes
/// files under a graph of this process that still has them open: a store
/// owned by another live graph throws [LocalStoreInUseException] and keeps
/// its files. (The web store deletes without claiming.)
Future<void> deleteApplicationSupportNodusStore({
  required String packageName,
  required String accountId,
}) async {
  final file = await _storeFile(packageName, accountId);
  final claim = await claimNativeStore(file.path);
  try {
    // SQLite keeps uncheckpointed writes beside the database file.
    for (final suffix in const ['', '-wal', '-shm', '-journal']) {
      final part = File('${file.path}$suffix');
      if (await part.exists()) await part.delete();
    }
  } finally {
    claim.release();
  }
}

Future<File> _storeFile(String packageName, String accountId) async {
  final directory = await getApplicationSupportDirectory();
  final safeAccountId = accountId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
  return File(
    path.join(directory.path, packageName, 'nodus', '$safeAccountId.sqlite'),
  );
}

QueryExecutor openNodusInMemoryExecutor() =>
    NativeDatabase.memory(setup: installNodusSqlFunctions);
