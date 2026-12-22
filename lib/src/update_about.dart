import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'gallery_layouts.dart';
import 'operation_cancellation.dart';
import 'pixiv_source.dart';
import 'update_source.dart';

class UpdateAbout extends StatefulWidget {
  const UpdateAbout({
    super.key,
    required this.source,
    required this.layouts,
    this.desktop = const MethodChannel('pixure/desktop'),
  });

  final UpdateSource source;
  final GalleryLayouts layouts;
  final MethodChannel desktop;

  @override
  State<UpdateAbout> createState() => _UpdateAboutState();
}

class _UpdateAboutState extends State<UpdateAbout> {
  String? _current;
  bool _ready = false;
  bool _selecting = false;
  bool _opening = false;
  OperationCancellation? _pending;
  UpdateCheck? _report;
  UpdateVerification? _verification;
  String? _message;

  bool get _previews => widget.layouts.enabled(GalleryOption.previewUpdates);
  bool get _busy => _pending != null || _selecting || _opening;

  @override
  void initState() {
    super.initState();
    _loadVersion();
  }

  Future<void> _loadVersion() async {
    String? version;
    try {
      version = await widget.desktop.invokeMethod<String>('pixureVersion');
    } catch (_) {
      // No update check is possible when we cannot identify this build.
    }
    if (mounted) {
      setState(() {
        _ready = true;
        _current = version;
      });
    }
  }

  @override
  void dispose() {
    _pending?.cancel();
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_busy) return;
    final save = widget.layouts.change(GalleryOption.previewUpdates);
    setState(() {
      _report = null;
      _verification = null;
      _message = null;
    });
    try {
      await save;
    } catch (_) {
      if (mounted) setState(() => _message = '无法保存通道，当前运行期间仍可使用。');
    }
  }

  Future<void> _check() async {
    final current = _current;
    if (current == null || _busy) return;
    final signal = OperationCancellation();
    final previews = _previews;
    setState(() {
      _pending = signal;
      _report = null;
      _verification = null;
      _message = '正在读取 GitHub 公开发布列表…';
    });
    try {
      final report = await widget.source.checkUpdates(
        current,
        previews,
        signal,
      );
      if (!mounted || signal.cancelled) return;
      setState(() {
        _report = report;
        _message = switch (report.status) {
          UpdateStatus.update => '发现可供手动下载的新版本。',
          UpdateStatus.current => '所选通道没有更新版本。',
          UpdateStatus.noRelease => '该通道暂时没有可用的公开发布。',
          UpdateStatus.incomplete => '发布列表未完整读取，不能判断是否有新版本。',
        };
      });
    } catch (error) {
      if (mounted && !signal.cancelled) {
        setState(() {
          _message = error is PixivException && error.code == 'rateLimited'
              ? 'GitHub 查询次数暂时用完，请稍后重试。'
              : '无法检查更新。请检查网络后重试，现有版本没有改变。';
        });
      }
    } finally {
      if (mounted) setState(() => _pending = null);
    }
  }

  Future<void> _openGitHub(UpdateRelease release) async {
    if (_busy) return;
    setState(() => _opening = true);
    try {
      final opened = await widget.desktop.invokeMethod<bool>(
        'openPixureRelease',
        release.tag,
      );
      if (opened != true && mounted) {
        setState(
          () => _message = '浏览器未打开，请在 GitHub 到 Ainatsumi/Pixure 的 Releases 查看。',
        );
      }
    } catch (_) {
      if (mounted) setState(() => _message = '无法打开浏览器，请在 GitHub 手动查看。');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _verify(UpdateRelease release) async {
    if (_busy || release.asset?.checkable != true) return;
    setState(() {
      _selecting = true;
      _verification = null;
    });
    String? path;
    try {
      path = await widget.desktop.invokeMethod<String>('pickUpdateZip');
    } catch (_) {
      if (mounted) setState(() => _message = '无法打开文件选择器。');
    } finally {
      if (mounted) setState(() => _selecting = false);
    }
    if (path == null || !mounted) return;
    final signal = OperationCancellation();
    setState(() {
      _pending = signal;
      _message = '正在只读核验 ZIP…';
    });
    try {
      final result = await widget.source.verifyUpdate(
        release.tag,
        path,
        signal,
      );
      if (!mounted || signal.cancelled) return;
      setState(() {
        _verification = result;
        _message = 'SHA-256 与官方附件一致，${result.files} 个文件的清单已核对。没有解压、安装或运行。';
      });
    } catch (error) {
      if (mounted && !signal.cancelled) {
        setState(
          () =>
              _message = switch (error is PixivException ? error.code : null) {
                'wrongSize' => '未通过：大小与官方 ZIP 不一致。',
                'wrongDigest' => '未通过：SHA-256 与官方 ZIP 不一致。',
                'invalidBundle' => '未通过：ZIP 或文件清单不符合 Pixure 安装包格式。',
                'checkAgain' => '本次版本检查已失效，请重新检查更新。',
                _ => '未通过：无法读取或核验所选 ZIP。',
              },
        );
      }
    } finally {
      if (mounted) setState(() => _pending = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    final release = report?.release;
    final update = release != null && report?.status == UpdateStatus.update;
    final asset = release?.asset;
    return AlertDialog(
      title: const Text('关于 Pixure'),
      scrollable: true,
      content: SizedBox(
        width: 500,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('当前版本：${_current ?? (_ready ? '无法识别' : '读取中…')}'),
            SwitchListTile(
              key: const ValueKey('updates-preview'),
              contentPadding: EdgeInsets.zero,
              title: const Text('包含预发行版'),
              subtitle: const Text('默认只看正式版。只有点击「检查更新」才访问 GitHub。'),
              value: _previews,
              onChanged: _busy ? null : (_) => _toggle(),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(
                onPressed: _current == null || _busy ? null : _check,
                child: const Text('检查更新'),
              ),
            ),
            if (_message case final message?)
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 8),
                child: Text(message, key: const ValueKey('update-message')),
              ),
            if (release != null) ...[
              Text(
                '公开版本：${release.version}${release.prerelease ? '（预发行）' : ''}',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              if (release.notes.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: SelectableText(release.notes),
                ),
              if (update && asset != null)
                Text(
                  '${asset.name} · ${(asset.size / 1048576).toStringAsFixed(1)} MiB',
                ),
              if (update && asset?.checkable != true)
                const Text('此发布没有可核验的 Windows 附件摘要，不能在此验证 ZIP。'),
              Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: _busy ? null : () => _openGitHub(release),
                    child: Text(
                      update && asset != null
                          ? '在 GitHub 手动下载'
                          : '查看 GitHub 发布说明',
                    ),
                  ),
                  if (update && asset?.checkable == true)
                    OutlinedButton(
                      onPressed: _busy ? null : () => _verify(release),
                      child: const Text('核验本地 ZIP'),
                    ),
                ],
              ),
            ],
            if (_verification case final result?)
              SelectableText('SHA-256：${result.sha256}'),
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Text(
                '只核对官方发布来源、ZIP 摘要与清单，不能代替独立的发布者签名。'
                'Pixure 不会下载、解压、安装或运行新包。可保留旧文件夹，新版有问题就退出并重新打开旧版；这不会回滚共享资料。',
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _selecting ? null : () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
