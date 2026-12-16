import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'pixiv_source.dart';

typedef RuntimeReport = ({
  String? python,
  String? pillow,
  bool? edge,
  bool bridge,
  String? issue,
});

abstract interface class RuntimeDiagnosticsSource {
  Future<RuntimeReport> checkRuntime();
}

typedef RuntimeCandidate = ({
  String label,
  String executable,
  List<String> prefix,
});

typedef RuntimeStart = Future<Process> Function(
  String executable,
  List<String> arguments,
);

class BridgeConnection {
  BridgeConnection(this.process, this.lines, this.errors, this.report);
  final Process process;
  final StreamIterator<String> lines;
  final Future<void> errors;
  final RuntimeReport report;
}

// Probe each candidate and require a protocol handshake before handing it to
// request dispatch. A broken launcher must not hide a working interpreter.
class BridgeRuntime {
  BridgeRuntime({
    Map<String, String>? environment,
    String? executable,
    RuntimeStart? start,
    this.timeout = const Duration(seconds: 5),
    Iterable<RuntimeCandidate>? candidates,
  }) : _environment = environment ?? Platform.environment,
       _executable = executable ?? Platform.resolvedExecutable,
       _start = start ?? ((exe, arguments) => Process.start(exe, arguments)),
       _provided = candidates;

  final Map<String, String> _environment;
  final String _executable;
  final RuntimeStart _start;
  final Duration timeout;
  final Iterable<RuntimeCandidate>? _provided;

  static const version = 1;
  static const _probe = '''
import json, sys
if sys.version_info < (3, 10):
    print(json.dumps({"python": ".".join(map(str, sys.version_info[:3])), "old": True}))
else:
    reply = {"python": ".".join(map(str, sys.version_info[:3]))}
    try:
        from PIL import Image, __version__
        Image.new("RGB", (1, 1)).tobytes()
        reply["pillow"] = __version__
    except Exception:
        pass
    print(json.dumps(reply))
''';

  Iterable<RuntimeCandidate> _candidates(String appDirectory) sync* {
    if (_provided case final candidates?) {
      yield* candidates;
      return;
    }
    if (_environment['PIXURE_PYTHON'] case final String explicit
        when explicit.trim().isNotEmpty) {
      yield (label: '指定的 Python', executable: explicit, prefix: const []);
    }
    final bundled = File('$appDirectory/runtime/python/python.exe');
    if (bundled.existsSync()) {
      yield (label: '随包 Python', executable: bundled.path, prefix: const []);
    }
    final seen = <String>{};
    final path = _environment.entries
        .where((value) => value.key.toUpperCase() == 'PATH')
        .firstOrNull
        ?.value;
    final local = _environment['LOCALAPPDATA'];
    final windows = _environment['WINDIR'];
    final roots = <String>[
      if (path != null) ...path.split(';'),
      ?windows,
      if (local != null) '$local/Programs/Python/Launcher',
    ];
    for (final (label, name, arguments) in [
      ('Python 启动器', 'py.exe', const ['-3']),
      ('系统 Python', 'python.exe', const <String>[]),
    ]) {
      for (final raw in roots) {
        final location = raw.trim().replaceAll('"', '');
        final normalized = location.replaceAll('\\', '/').toLowerCase();
        // Do not activate a Microsoft Store placeholder or a network share.
        if (!RegExp(r'^[a-z]:/').hasMatch(normalized) ||
            normalized.contains('/microsoft/windowsapps')) {
          continue;
        }
        final file = File('$location/$name');
        if (file.existsSync() && seen.add(file.absolute.path.toLowerCase())) {
          yield (label: label, executable: file.path, prefix: arguments);
        }
      }
    }
    if (local != null) {
      final programs = Directory('$local/Programs/Python');
      try {
        final folders = programs.listSync(followLinks: false)
          ..sort((a, b) => b.path.compareTo(a.path));
        for (final folder in folders) {
          if (folder is! Directory) continue;
          final file = File('${folder.path}/python.exe');
          if (file.existsSync() && seen.add(file.absolute.path.toLowerCase())) {
            yield (
              label: '已安装 Python',
              executable: file.path,
              prefix: const [],
            );
          }
        }
      } on FileSystemException {
        // Standard Python installation is optional if another runtime exists.
      }
    }
  }

  Future<BridgeConnection> connect() async {
    final app = File(_executable).parent.path;
    final override = _environment['PIXURE_BRIDGE_SCRIPT'];
    final script = File(
      override != null && override.isNotEmpty
          ? override
          : '$app/data/python/pixiv_bridge.py',
    );
    if (!script.existsSync()) {
      throw const PixivException(
        '桥接文件缺失。请重新完整解压或安装 Pixure，不要只移动 pixure.exe。',
        code: 'runtime',
      );
    }
    final reasons = <String>[];
    var foundPython = false, foundPillow = false;
    for (final candidate in _candidates(app)) {
      final probe = await _testPython(candidate);
      final python = probe?['python'];
      final pillow = probe?['pillow'];
      if (python is! String || python.isEmpty) {
        reasons.add('${candidate.label}未启动或无法识别');
        continue;
      }
      foundPython = true;
      if (probe?['old'] == true) {
        reasons.add('${candidate.label}为 $python，低于 3.10');
        continue;
      }
      if (pillow is! String || pillow.isEmpty) {
        reasons.add('${candidate.label} $python 缺少可用 Pillow');
        continue;
      }
      foundPillow = true;
      Process? process;
      StreamIterator<String>? lines;
      try {
        final child = process = await _start(candidate.executable, [
          ...candidate.prefix,
          '-X',
          'utf8',
          '-B',
          '-u',
          script.absolute.path,
        ]);
        final errors = child.stderr.drain<void>();
        unawaited(errors.then<void>((_) {}, onError: (Object _) {}));
        lines = StreamIterator(_lines(child.stdout));
        unawaited(child.stdin.done.then<void>((_) {}, onError: (Object _) {}));
        child.stdin.writeln('{"id":0,"op":"hello"}');
        if (!await lines.moveNext().timeout(timeout)) {
          throw const FormatException('No bridge handshake');
        }
        final message = jsonDecode(lines.current);
        if (message is! Map ||
            message['id'] != 0 ||
            message['result'] is! Map) {
          throw const FormatException('Invalid bridge handshake');
        }
        final hello = message['result'] as Map;
        if (hello['version'] != version ||
            hello['downloadRoot'] is! String ||
            (hello['downloadRoot'] as String).isEmpty) {
          throw const FormatException('Incompatible bridge handshake');
        }
        final checks = hello['checks'];
        return BridgeConnection(child, lines, errors, (
          python: python,
          pillow: pillow,
          edge: checks is Map ? checks['edge'] as bool? : null,
          bridge: true,
          issue: null,
        ));
      } catch (_) {
        reasons.add('${candidate.label}的桥接未通过握手');
        process?.kill();
        if (lines != null) {
          unawaited(lines.cancel().then<void>((_) {}, onError: (Object _) {}));
        }
      }
    }
    final help = foundPillow
        ? '有可用的 Python 和 Pillow，但桥接握手失败。请核对文件摘要，完整解压或重新安装。'
        : foundPython
        ? '请安装 Python 3.10 或更新版本，并用同一解释器运行 python -m pip install -r requirements.txt。'
        : '未找到可用的 Python。请安装 Python 3.10 或更新版本，再运行 python -m pip install -r requirements.txt。';
    throw PixivException(
      reasons.isEmpty ? help : '$help\n${reasons.join('；')}。',
      code: 'runtime',
    );
  }

  static Stream<String> _lines(Stream<List<int>> stream) => stream
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter());

  Future<Map?> _testPython(RuntimeCandidate candidate) async {
    Process? process;
    try {
      final child = process = await _start(candidate.executable, [
        ...candidate.prefix,
        '-X',
        'utf8',
        '-B',
        '-c',
        _probe,
      ]);
      final tasks = await Future.wait<Object?>([
        child.exitCode,
        _lines(child.stdout).join(),
        child.stderr.drain<void>(),
      ]).timeout(timeout);
      if (tasks[0] != 0) return null;
      final reply = jsonDecode(tasks[1]! as String);
      return reply is Map ? reply : null;
    } catch (_) {
      process?.kill();
      return null;
    }
  }
}
