import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'network_route.dart';
import 'operation_cancellation.dart';

class NetworkSettings extends StatefulWidget {
  const NetworkSettings({
    super.key,
    required this.source,
    required this.loginNotice,
  });

  final NetworkSettingsSource source;
  final String Function() loginNotice;

  @override
  State<NetworkSettings> createState() => _NetworkSettingsState();
}

class _NetworkSettingsState extends State<NetworkSettings> {
  final _server = TextEditingController();
  NetworkMode _mode = NetworkMode.system;
  bool _loaded = false;
  bool _saving = false;
  OperationCancellation? _check;
  String? _message;
  List<NetworkCheck> _results = const [];
  NetworkMode? _checkedMode;

  bool get _busy => _saving || _check != null;
  bool get _editable => _loaded && !_busy;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final route = await widget.source.networkRoute();
      if (!mounted) return;
      _server.text = route.server ?? '';
      setState(() {
        _mode = route.mode;
        _loaded = true;
        if (route.recovered) _message = '网络配置无法读取，当前使用系统默认。';
      });
    } catch (_) {
      if (mounted) setState(() => _message = '无法读取网络设置，请检查运行环境。');
    }
  }

  @override
  void dispose() {
    _check?.cancel();
    _server.dispose();
    super.dispose();
  }

  NetworkRoute? _draft() {
    final entered = _server.text.trim();
    if (_mode != NetworkMode.manual) return NetworkRoute(_mode);
    if (NetworkRoute.looksLikeServer(entered)) {
      return NetworkRoute(_mode, server: entered);
    }
    setState(() => _message = '请输入无账号密码的 HTTP 代理，例如 127.0.0.1:8080。');
    return null;
  }

  void _clearResult() {
    _checkedMode = null;
    _results = const [];
    _message = null;
  }

  Future<void> _save({bool restore = false}) async {
    if (!_editable) return;
    final route = restore ? const NetworkRoute(NetworkMode.system) : _draft();
    if (route == null) return;
    setState(() {
      _saving = true;
      _message = null;
    });
    try {
      final saved = await widget.source.saveNetworkRoute(route);
      if (!mounted) return;
      _server.text = saved.server ?? '';
      setState(() {
        if (restore) _clearResult();
        _mode = saved.mode;
        _message = restore
            ? '已恢复跟随系统。新请求使用新配置。'
            : '已保存。进行中的请求不受影响，下一次新请求使用新配置。';
      });
    } catch (_) {
      if (mounted) setState(() => _message = '未能保存。请检查代理格式或目录权限；原设置不变。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _test() async {
    if (!_editable) return;
    final route = _draft();
    if (route == null) return;
    final cancellation = OperationCancellation();
    setState(() {
      _clearResult();
      _check = cancellation;
    });
    try {
      final result = await widget.source.checkNetwork(route, cancellation);
      if (!mounted || cancellation.cancelled) return;
      setState(() {
        _checkedMode = route.mode;
        _results = result;
        if (result.isEmpty) _message = '没有收到可用的诊断结果。';
      });
    } catch (_) {
      if (mounted && !cancellation.cancelled) {
        setState(() => _message = '未能完成检测，请在稍后重试。');
      }
    } finally {
      if (mounted) setState(() => _check = null);
    }
  }

  Future<void> _copy() async {
    final mode = _checkedMode;
    if (mode == null || _results.isEmpty) return;
    final report = [
      'Pixure 网络诊断（${mode.label}）',
      for (final check in _results) '${check.target.label}：${check.summary}',
    ].join('\n');
    try {
      await Clipboard.setData(ClipboardData(text: report));
      if (mounted) setState(() => _message = '已复制不含代理地址和账号信息的诊断。');
    } catch (_) {
      if (mounted) setState(() => _message = '无法访问剪贴板。');
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('网络'),
    scrollable: true,
    content: SizedBox(
      width: 456,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('仅影响 Pixure 的专用 Edge 和 Python；不会修改 Windows 或常用浏览器的设置。'),
          const SizedBox(height: 10),
          DropdownButton<NetworkMode>(
            key: const ValueKey('network-mode'),
            isExpanded: true,
            value: _mode,
            items: [
              for (final mode in NetworkMode.values)
                DropdownMenuItem(value: mode, child: Text(mode.label)),
            ],
            onChanged: _editable
                ? (mode) {
                    if (mode != null) {
                      setState(() {
                        _mode = mode;
                        _clearResult();
                      });
                    }
                  }
                : null,
          ),
          if (_mode == NetworkMode.manual)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: TextField(
                key: const ValueKey('network-proxy'),
                controller: _server,
                enabled: _editable,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'HTTP 代理地址',
                  hintText: '127.0.0.1:8080',
                ),
                onChanged: (_) => setState(_clearResult),
              ),
            ),
          const Text(
            '跟随系统时，Edge 使用 Windows／组织规则；Python 使用它可识别的系统或环境代理，不执行 PAC 脚本。'
            ' 手动模式不支持密码、SOCKS 或 PAC。已开启的专用 Edge 登录窗需先关闭再重开。',
          ),
          const SizedBox(height: 12),
          Text(widget.loginNotice()),
          const SizedBox(height: 6),
          const Text(
            '检测通过 Python 匿名访问这三个公开服务，不打开 Edge、不使用 Cookie、不检查更新。Edge 的 PAC 或组织规则可能不同。测试当前选项，不会自动保存。',
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              OutlinedButton(
                onPressed: _editable ? _test : null,
                child: Text(_check == null ? '检测连接' : '检测中…'),
              ),
              TextButton(
                onPressed: _editable ? () => _save(restore: true) : null,
                child: const Text('恢复默认'),
              ),
              if (_results.isNotEmpty)
                TextButton(
                  onPressed: _busy ? null : _copy,
                  child: const Text('复制诊断'),
                ),
            ],
          ),
          for (final result in _results)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(result.target.label),
              subtitle: Text(result.summary),
            ),
          if (_message case final message?)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(message, key: const ValueKey('network-message')),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: _saving ? null : () => Navigator.of(context).pop(),
        child: const Text('关闭'),
      ),
      FilledButton(
        onPressed: _editable ? () => _save() : null,
        child: const Text('保存网络设置'),
      ),
    ],
  );
}
