import 'package:drift/drift.dart';

/// Lets a local store's ownership claim go once its executor has closed, so
/// the next claimant only opens the store after this graph stopped using it.
final class ReleaseClaimOnClose extends QueryInterceptor {
  ReleaseClaimOnClose(this._release);

  final void Function() _release;

  @override
  Future<void> close(QueryExecutor inner) async {
    try {
      await inner.close();
    } finally {
      _release();
    }
  }
}
