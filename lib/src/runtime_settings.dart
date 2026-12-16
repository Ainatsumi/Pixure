import 'package:material_ui/material_ui.dart';

import 'bridge_runtime.dart';

class RuntimeSettings extends StatefulWidget {
  const RuntimeSettings({required this.source, super.key});

  final RuntimeDiagnosticsSource source;

  @override
  State<RuntimeSettings> createState() => _RuntimeSettingsState();
}

class _RuntimeSettingsState extends State<RuntimeSettings> {
  late Future<RuntimeReport> _checking;

  @override
  void initState() {
    super.initState();
    _checking = widget.source.checkRuntime();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('运行环境'),
    scrollable: true,
    content: SizedBox(
      width: 440,
      child: FutureBuilder<RuntimeReport>(
        future: _checking,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const LinearProgressIndicator();
          }
          final report = snapshot.data;
          if (report == null) {
            return const Text('暂时无法检查运行环境，请重试。');
          }
          final edge = switch (report.edge) {
            true => '已找到 Microsoft Edge',
            false => '未找到。请安装或修复 Microsoft Edge；本地图库仍可使用。',
            null => '未检测',
          };
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Python：${report.python ?? '未通过检查'}'),
              Text('Pillow：${report.pillow ?? '未通过检查'}'),
              Text('Edge：$edge'),
              Text('桥接：${report.bridge ? '握手通过' : '未连接'}'),
              if (report.issue case final issue?) ...[
                const SizedBox(height: 12),
                SelectableText(issue),
              ],
              const SizedBox(height: 12),
              const Text('此检查不会打开 Pixiv 或登录账户。若刚安装依赖，请点「重新检查」。'),
            ],
          );
        },
      ),
    ),
    actions: [
      TextButton(
        onPressed: () {
          final next = widget.source.checkRuntime();
          setState(() {
            _checking = next;
          });
        },
        child: const Text('重新检查'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
    ],
  );
}
