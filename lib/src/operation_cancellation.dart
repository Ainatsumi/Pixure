import 'dart:async';

/// One request's cooperative stop signal, independent of other bridge work.
class OperationCancellation {
  final _cancelled = Completer<void>();

  bool get cancelled => _cancelled.isCompleted;
  Future<void> get whenCancelled => _cancelled.future;

  void cancel() {
    if (!_cancelled.isCompleted) _cancelled.complete();
  }
}
