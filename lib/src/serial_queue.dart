import 'dart:async';

/// Runs async operations one at a time, in the order they were added.
///
/// A failing operation does not stop the ones queued after it.
class SerialQueue {
  Future<void> _tail = Future.value();

  Future<T> run<T>(Future<T> Function() operation) {
    final result = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        result.complete(await operation());
      } catch (e, s) {
        result.completeError(e, s);
      }
    });
    return result.future;
  }
}
