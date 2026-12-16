import 'package:material_ui/material_ui.dart';

import 'pixiv_source.dart';
import 'search_preferences.dart';

class DiscoverDialog extends StatefulWidget {
  const DiscoverDialog({
    super.key,
    required this.prefs,
    required this.source,
    required this.topics,
    required this.save,
  });
  final SearchPreferences prefs;
  final PixivSource source;
  final Set<String> topics;
  final VoidCallback save;

  @override
  State<DiscoverDialog> createState() => _DiscoverDialogState();
}

class _DiscoverDialogState extends State<DiscoverDialog> {
  late Future<List<String>> hot = widget.source.searchTags();
  final tag = TextEditingController();
  bool manage = false;
  bool expanded = false;
  bool clearing = false;

  @override
  void dispose() {
    tag.dispose();
    super.dispose();
  }

  void change(VoidCallback update) {
    setState(update);
    widget.save();
  }

  void block() {
    final name = tag.text
        .trim()
        .replaceFirst(RegExp(r'^#'), '')
        .trim()
        .toLowerCase();
    if (name.isEmpty) return;
    change(() {
      widget.prefs.blocked.add(name);
      tag.clear();
    });
  }

  Widget chips(
    Iterable<String> words, {
    bool history = false,
    bool blocked = false,
  }) => Wrap(
    spacing: 7,
    runSpacing: 4,
    children: [
      for (final word in words)
        InputChip(
          label: Text(word, maxLines: 1, overflow: TextOverflow.ellipsis),
          onPressed: blocked ? null : () => Navigator.pop(context, word),
          deleteButtonTooltipMessage: blocked ? '解除屏蔽' : '删除记录',
          onDeleted: history || blocked
              ? () => change(() {
                  if (blocked) {
                    widget.prefs.blocked.remove(word);
                  } else {
                    widget.prefs.history.remove(word);
                    clearing = false;
                  }
                })
              : null,
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final prefs = widget.prefs;
    final style = Theme.of(context).textTheme.titleSmall;
    return AlertDialog(
      scrollable: true,
      title: Row(
        children: [
          Text(manage ? '标签屏蔽' : '发现'),
          const Spacer(),
          TextButton.icon(
            onPressed: () => setState(() => manage = !manage),
            icon: Icon(manage ? Icons.arrow_back_rounded : Icons.block_rounded),
            label: Text(manage ? '返回发现' : '标签屏蔽 · ${prefs.blocked.length}'),
          ),
        ],
      ),
      content: SizedBox(
        width: 530,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: manage
              ? [
                  const Text(
                    '按完整标签匹配，忽略英文大小写。仅隐藏带有这些标签的 Pixiv 图库作品，不影响本地图片或账号。',
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: tag,
                    onSubmitted: (_) => block(),
                    maxLength: 100,
                    decoration: InputDecoration(
                      hintText: '输入要屏蔽的标签',
                      suffixIcon: IconButton(
                        onPressed: block,
                        tooltip: '添加屏蔽',
                        icon: const Icon(Icons.add_rounded),
                      ),
                    ),
                  ),
                  chips(prefs.blocked, blocked: true),
                ]
              : [
                  Row(
                    children: [
                      Icon(
                        Icons.local_fire_department_rounded,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Text('Pixiv 热门标签', style: style),
                      const Spacer(),
                      TextButton(
                        onPressed: () => setState(() => expanded = !expanded),
                        child: Text(expanded ? '收起' : '展开全部'),
                      ),
                    ],
                  ),
                  FutureBuilder<List<String>>(
                    future: hot,
                    builder: (context, snapshot) {
                      if (snapshot.connectionState != ConnectionState.done) {
                        return const LinearProgressIndicator();
                      }
                      if (!snapshot.hasData || snapshot.data!.isEmpty) {
                        return TextButton.icon(
                          icon: const Icon(Icons.refresh),
                          label: const Text('热门标签加载失败，点击重试'),
                          onPressed: () =>
                              setState(() => hot = widget.source.searchTags()),
                        );
                      }
                      final words = snapshot.data!.where(
                        (t) => !prefs.blocked.contains(t.toLowerCase()),
                      );
                      return chips(expanded ? words : words.take(10));
                    },
                  ),
                  const SizedBox(height: 16),
                  Text('探索标签', style: style),
                  const SizedBox(height: 6),
                  chips(
                    widget.topics
                        .where((t) => !prefs.blocked.contains(t.toLowerCase()))
                        .take(14),
                  ),
                  const Divider(height: 24),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('在线搜索建议'),
                    subtitle: const Text('开启后，输入两个字符并停顿时会把输入词发送到 Pixiv'),
                    value: prefs.online,
                    onChanged: (v) => change(() => prefs.online = v),
                  ),
                  if (prefs.history.isNotEmpty) ...[
                    Row(
                      children: [
                        Text('最近搜索', style: style),
                        const Spacer(),
                        TextButton(
                          onPressed: () {
                            if (!clearing) {
                              setState(() => clearing = true);
                              return;
                            }
                            change(() => prefs.history.clear());
                          },
                          child: Text(clearing ? '确认清空' : '清空记录'),
                        ),
                      ],
                    ),
                    chips(prefs.history, history: true),
                  ],
                ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
