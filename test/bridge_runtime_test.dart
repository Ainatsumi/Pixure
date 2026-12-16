import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pixure/src/bridge_runtime.dart';
import 'package:pixure/src/pixiv_source.dart';
import 'package:pixure/src/runtime_settings.dart';

class _Capture implements StreamConsumer<List<int>> {
  final bytes = <int>[];

  @override
  Future<void> addStream(Stream<List<int>> stream) =>
      stream.forEach(bytes.addAll);

  @override
  Future<void> close() async {}
}

class _Process implements Process {
  _Process(String? reply) {
    if (reply != null) {
      _output.add(utf8.encode('$reply\n'));
      unawaited(_output.close());
      _exit.complete(0);
    }
  }

  final _sent = _Capture();
  final _output = StreamController<List<int>>();
  final _exit = Completer<int>();
  var killed = false;

  @override
  late final stdin = IOSink(_sent);
  @override
  Stream<List<int>> get stdout => _output.stream;
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  Future<int> get exitCode => _exit.future;
  @override
  int get pid => 127;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    if (!_exit.isCompleted) _exit.complete(1);
    if (!_output.isClosed) unawaited(_output.close());
    return true;
  }
}

class _Report implements RuntimeDiagnosticsSource {
  int checks = 0;

  @override
  Future<RuntimeReport> checkRuntime() async {
    checks++;
    return (
      python: '3.12.0',
      pillow: '11.0.0',
      edge: checks > 1,
      bridge: true,
      issue: null,
    );
  }
}

void main() {
  late Directory home;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('pixure-runtime-test-');
  });
  tearDown(() async => home.delete(recursive: true));

  RuntimeCandidate runtime(String name) =>
      (label: name, executable: name, prefix: const []);

  final hello = jsonEncode({
    'id': 0,
    'result': {
      'version': 1,
      'downloadRoot': 'C:/test/pixiv',
      'checks': {'edge': true},
    },
  });

  test(
    'runtime falls through incompatible Python, missing Pillow and bad bridge',
    () async {
      final script = await File('${home.path}/pixiv_bridge.py').create();
      final events = <(String, bool)>[];
      final invalid = _Process('{"id":0,"result":{"version":0}}');
      final ready = _Process(hello);
      final runtimeCheck = BridgeRuntime(
        environment: {'PIXURE_BRIDGE_SCRIPT': script.path},
        candidates: [
          runtime('old'),
          runtime('bare'),
          runtime('bad'),
          runtime('ready'),
        ],
        start: (exe, arguments) async {
          final probe = arguments.contains('-c');
          events.add((exe, probe));
          return switch ((exe, probe)) {
            ('old', true) => _Process('{"python":"3.9.5","old":true}'),
            ('bare', true) => _Process('{"python":"3.12.0"}'),
            (_, true) => _Process('{"python":"3.12.0","pillow":"11.0.0"}'),
            ('bad', false) => invalid,
            ('ready', false) => ready,
            _ => throw StateError('unexpected launch'),
          };
        },
      );

      final connection = await runtimeCheck.connect();
      expect(connection.process, same(ready));
      expect(connection.report, (
        python: '3.12.0',
        pillow: '11.0.0',
        edge: true,
        bridge: true,
        issue: null,
      ));
      expect(events, [
        ('old', true),
        ('bare', true),
        ('bad', true),
        ('bad', false),
        ('ready', true),
        ('ready', false),
      ]);
      expect(invalid.killed, isTrue);
      await ready.stdin.flush();
      expect(utf8.decode(ready._sent.bytes), contains('"op":"hello"'));
      await ready.stdin.close();
      await connection.lines.cancel();
    },
  );

  test('hung handshake is stopped before using a working candidate', () async {
    final script = await File('${home.path}/pixiv_bridge.py').create();
    final stuck = _Process(null);
    final runtimeCheck = BridgeRuntime(
      environment: {'PIXURE_BRIDGE_SCRIPT': script.path},
      candidates: [runtime('stuck'), runtime('okay')],
      timeout: const Duration(milliseconds: 100),
      start: (exe, arguments) async {
        if (arguments.contains('-c')) {
          return _Process('{"python":"3.12.0","pillow":"11.0.0"}');
        }
        return exe == 'stuck' ? stuck : _Process(hello);
      },
    );
    final connection = await runtimeCheck.connect();
    expect(stuck.killed, isTrue);
    await connection.lines.cancel();
    await connection.process.stdin.close();
  });

  test(
    'missing bridge explains complete extraction without trying any Python',
    () async {
      final launch = BridgeRuntime(
        environment: {'PIXURE_BRIDGE_SCRIPT': '${home.path}/missing.py'},
        candidates: [runtime('unexpected')],
        start: (_, _) async => throw StateError('must not start'),
      );
      await expectLater(
        launch.connect(),
        throwsA(
          isA<PixivException>()
              .having((e) => e.code, 'code', 'runtime')
              .having((e) => e.message, 'advice', contains('完整解压')),
        ),
      );
    },
  );

  test(
    'wrong protocol reports integrity problem, not missing dependencies',
    () async {
      final script = await File('${home.path}/pixiv_bridge.py').create();
      final launch = BridgeRuntime(
        environment: {'PIXURE_BRIDGE_SCRIPT': script.path},
        candidates: [runtime('usable')],
        start: (_, arguments) async => _Process(
          arguments.contains('-c')
              ? '{"python":"3.12.0","pillow":"11.0.0"}'
              : '{"id":0,"result":{"version":2}}',
        ),
      );
      await expectLater(
        launch.connect(),
        throwsA(
          isA<PixivException>().having(
            (e) => e.message,
            'advice',
            contains('桥接握手失败'),
          ),
        ),
      );
    },
  );

  testWidgets(
    'diagnostics keep local gallery available without Edge and recheck',
    (tester) async {
      final report = _Report();
      await tester.pumpWidget(
        MaterialApp(home: RuntimeSettings(source: report)),
      );
      await tester.pumpAndSettle();
      expect(find.text('桥接：握手通过'), findsOneWidget);
      expect(find.textContaining('本地图库仍可使用'), findsOneWidget);
      await tester.tap(find.text('重新检查'));
      await tester.pumpAndSettle();
      expect(report.checks, 2);
      expect(find.text('Edge：已找到 Microsoft Edge'), findsOneWidget);
    },
  );
}
