import 'package:material_ui/material_ui.dart';

import 'preview_cache.dart';
import 'loading_performance.dart';

class CacheSettings extends StatefulWidget {
  const CacheSettings({super.key, required this.source});

  final PreviewCacheSource source;

  @override
  State<CacheSettings> createState() => _CacheSettingsState();
}

class _CacheSettingsState extends State<CacheSettings> {
  static const _mib = 1024 * 1024;
  static const _names = {
    'pixiv': '在线预览（含旧缓存）',
    'original': '原图预览',
    'local': '本地图库预览',
    'ugoira': '动图预览',
  };

  PreviewCacheState? _cache;
  bool _working = true;
  String? _note;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _query();
  }

  Future<void> _query({int? limit, String? clear}) async {
    setState(() {
      _working = true;
      _failed = false;
      _note = null;
    });
    try {
      final snapshot = await widget.source.previewCache(
        limit: limit,
        clear: clear,
      );
      if (!mounted) return;
      setState(() {
        _cache = snapshot;
        if (clear != null) {
          _note = snapshot.skipped == 0
              ? '已清理选中的预览缓存。'
              : '已清理；另外有 ${snapshot.skipped} 个在用或暂不可清理的文件。';
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _failed = true;
          _note = '暂时无法访问缓存，请重试。';
        });
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  String _size(int bytes) => bytes < _mib
      ? '${(bytes / 1024).toStringAsFixed(1)} KiB'
      : '${(bytes / _mib).toStringAsFixed(1)} MiB';

  Future<void> _confirm(String value) async {
    final what = _names[value] ?? '全部预览缓存';
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('清理$what？'),
        content: const Text('只清理 Pixure 生成的缓存。已下载文件、图库原图、历史和账号数据都不会改动。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清理'),
          ),
        ],
      ),
    );
    if (mounted && ok == true) await _query(clear: value);
  }

  @override
  Widget build(BuildContext context) {
    final cache = _cache;
    final options = {
      64,
      256,
      512,
      1024,
      2048,
      4096,
      8192,
      if (cache != null) cache.limit ~/ _mib,
    }.toList()..sort();
    return AlertDialog(
      title: const Text('预览缓存'),
      scrollable: true,
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('超过上限时优先清理最久未使用的预览。正在读取的图会暂时保留。'),
            if (_working)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 10),
                child: LinearProgressIndicator(),
              ),
            if (cache != null) ...[
              const SizedBox(height: 10),
              Text(
                '总占用：${_size(cache.bytes.values.fold(0, (a, b) => a + b))} · ${cache.count} 个文件',
              ),
              Row(
                children: [
                  const Expanded(child: Text('容量上限')),
                  DropdownButton<int>(
                    value: cache.limit ~/ _mib,
                    items: [
                      for (final option in options)
                        DropdownMenuItem(
                          value: option,
                          child: Text('$option MiB'),
                        ),
                    ],
                    onChanged: _working
                        ? null
                        : (value) {
                            if (value != null) _query(limit: value * _mib);
                          },
                  ),
                ],
              ),
              for (final (kind, label) in _names.entries.map(
                (e) => (e.key, e.value),
              ))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(label),
                  subtitle: Text(_size(cache.bytes[kind] ?? 0)),
                  trailing: TextButton(
                    onPressed: _working ? null : () => _confirm(kind),
                    child: const Text('清理'),
                  ),
                ),
            ],
            if (_note != null) Text(_note!),
            const Divider(height: 28),
            ListenableBuilder(
              listenable: LoadingPerformance.current,
              builder: (context, _) {
                final perf = LoadingPerformance.current;
                final timings = perf.latestList;
                final image = perf.latestImage;
                final frame = perf.firstLargeFrame;
                String info(RequestTimings value) =>
                    '排队 ${value.queue.round()} ms · Edge 启动 ${value.edge.round()} ms · 网络 ${value.network.round()} ms';
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('最近加载耗时'),
                    if (timings != null) Text('列表 / 详情：${info(timings)}'),
                    if (image != null) Text('当前大图请求：${info(image)}'),
                    if (frame != null) Text('大图首帧：${frame.inMilliseconds} ms'),
                    if (timings == null && image == null && frame == null)
                      const Text('打开列表或大图后显示测量值。'),
                  ],
                );
              },
            ),
          ],
        ),
      ),
      actions: [
        if (_failed)
          TextButton(
            onPressed: _working ? null : _query,
            child: const Text('重试'),
          ),
        if (cache != null)
          TextButton(
            onPressed: _working ? null : () => _confirm('all'),
            child: const Text('清理全部缓存'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
