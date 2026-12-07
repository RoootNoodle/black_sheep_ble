import 'package:black_sheep_ble/src/serial_queue.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('runs operations one at a time in order', () async {
    final queue = SerialQueue();
    final log = <String>[];
    Future<int> op(String name, int ms) => queue.run(() async {
          log.add('start $name');
          await Future<void>.delayed(Duration(milliseconds: ms));
          log.add('end $name');
          return ms;
        });

    final results = await Future.wait([op('a', 20), op('b', 1), op('c', 5)]);
    expect(results, [20, 1, 5]);
    expect(log, ['start a', 'end a', 'start b', 'end b', 'start c', 'end c']);
  });

  test('a failing operation does not block the next one', () async {
    final queue = SerialQueue();
    final failing = queue.run<void>(() async => throw StateError('boom'));
    final next = queue.run(() async => 42);
    await expectLater(failing, throwsStateError);
    expect(await next, 42);
  });
}
