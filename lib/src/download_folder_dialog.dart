import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

typedef DownloadFolderChoice = ({String? path, bool remember});

class DownloadFolderDialog extends StatefulWidget {
  const DownloadFolderDialog({
    super.key,
    required this.path,
    required this.pickFolder,
    this.taskOnly = false,
  });

  final String path;
  final Future<String?> Function() pickFolder;
  final bool taskOnly;

  @override
  State<DownloadFolderDialog> createState() => _DownloadFolderDialogState();
}

class _DownloadFolderDialogState extends State<DownloadFolderDialog> {
  late final TextEditingController _path = TextEditingController.fromValue(
    TextEditingValue(
      text: widget.path,
      selection: TextSelection(baseOffset: 0, extentOffset: widget.path.length),
    ),
  );
  String? _error;
  bool _remember = false;
  bool _picking = false;

  @override
  void dispose() {
    _path.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    setState(() {
      _picking = true;
      _error = null;
    });
    try {
      final value = await widget.pickFolder();
      if (mounted && value != null) _path.text = value;
    } on MissingPluginException {
      if (mounted) setState(() => _error = '文件夹选择器不可用，可以输入路径。');
    } on PlatformException {
      if (mounted) setState(() => _error = '无法打开文件夹选择器，可以输入路径。');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  void _save() {
    if (_picking) return;
    final value = _path.text.trim();
    if (!_isValidPath(value)) {
      setState(() => _error = '请输入有效的绝对路径');
      return;
    }
    Navigator.of(context)
        .pop<DownloadFolderChoice>((path: value, remember: _remember));
  }

  bool _isValidPath(String value) {
    if (value.isEmpty || !Directory(value).isAbsolute) return false;
    try {
      Uri.file(value, windows: Platform.isWindows);
      return true;
    } on ArgumentError {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: Text(widget.taskOnly ? '改目录重试' : '原图保存位置'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _path,
              autofocus: true,
              decoration: InputDecoration(
                errorText: _error,
                suffixIcon: IconButton(
                  tooltip: '选择保存文件夹',
                  onPressed: _picking ? null : _pick,
                  icon: const Icon(Icons.folder_open_outlined),
                ),
              ),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              onSubmitted: (_) => _save(),
            ),
            if (widget.taskOnly)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Text('只更改这项下载。已保存的文件留在原处。'),
              )
            else
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('设为默认保存位置'),
                subtitle: const Text('关闭时仅对本次运行的新下载生效'),
                value: _remember,
                onChanged: (enabled) => setState(() => _remember = enabled),
              ),
          ],
        ),
      ),
      actions: [
        if (!widget.taskOnly)
          TextButton(
            onPressed: _picking
                ? null
                : () => Navigator.of(context)
                      .pop<DownloadFolderChoice>((path: null, remember: true)),
            child: const Text('恢复系统默认'),
          ),
        TextButton(
          onPressed: _picking ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _picking ? null : _save,
          child: Text(widget.taskOnly ? '重试' : '保存'),
        ),
      ],
    );
  }
}
