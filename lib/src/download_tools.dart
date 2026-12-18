import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'download_queue.dart';
import 'local_library.dart';
import 'operation_cancellation.dart';
import 'pixiv_source.dart';

Future<List<PixivWork>?> chooseBatch(
  BuildContext context,
  List<PixivWork> works,
  Widget Function(PixivWork) cover,
  String destination,
) {
  final selected = <String>{};
  return showDialog<List<PixivWork>>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: const Text('批量下载原图'),
        content: SizedBox(
          width: 570,
          height: 430,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '已加载的静态作品 · 每部下载全部页',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              Text(destination, maxLines: 2, overflow: TextOverflow.ellipsis),
              CheckboxListTile(
                tristate: true,
                title: Text('全选 · ${selected.length} / ${works.length}'),
                value: selected.isEmpty
                    ? false
                    : selected.length == works.length
                    ? true
                    : null,
                onChanged: (_) => update(() {
                  if (selected.length == works.length) {
                    selected.clear();
                  } else {
                    selected.addAll(works.map((w) => w.id));
                  }
                }),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: works.length,
                  itemBuilder: (_, i) {
                    final w = works[i];
                    return CheckboxListTile(
                      secondary: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox.square(dimension: 48, child: cover(w)),
                      ),
                      title: Text(
                        w.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${w.author} · ${w.pageCount} 页 · ${w.id}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      value: selected.contains(w.id),
                      onChanged: (add) => update(() {
                        if (add == true) {
                          selected.add(w.id);
                        } else {
                          selected.remove(w.id);
                        }
                      }),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: selected.isEmpty
                ? null
                : () => Navigator.pop(
                    context,
                    works.where((w) => selected.contains(w.id)).toList(),
                  ),
            child: const Text('加入队列'),
          ),
        ],
      ),
    ),
  );
}

Future<void> downloadTools(
  BuildContext context,
  DownloadQueue queue,
  Future<void> Function(String) reveal,
) async {
  var query = '';
  var template = queue.template;
  await showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) {
        final valid =
            template.isEmpty ||
            (template.contains('{page}') &&
                !RegExp(r'[{}]').hasMatch(
                  template.replaceAll(
                    RegExp(r'\{(id|title|author|page)\}'),
                    '',
                  ),
                ));
        return AlertDialog(
          title: const Text('下载历史与命名'),
          content: SizedBox(
            width: 640,
            height: 500,
            child: ListenableBuilder(
              listenable: queue,
              builder: (_, child) {
                final records = queue.history
                    .where((r) => r.matches(query))
                    .toList();
                return Column(
                  children: [
                    TextFormField(
                      initialValue: template,
                      maxLength: 100,
                      onChanged: (value) =>
                          update(() => template = value.trim()),
                      decoration: InputDecoration(
                        labelText: '新任务文件名 · 留空沿用原名',
                        hintText: '{author} - {title}_{id}_p{page}',
                        helperText: '可用 {author}、{title}、{id}、{page}，自动保留扩展名',
                        errorText: valid ? null : '请包含 {page} 并检查变量名',
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: valid && template != queue.template
                            ? () => queue.setTemplate(template)
                            : null,
                        child: Text(
                          template == queue.template ? '已保存' : '保存命名模板',
                        ),
                      ),
                    ),
                    if (queue.historyError) const Text('历史或模板读写失败，请检查数据目录。'),
                    TextField(
                      onChanged: (value) => update(() => query = value),
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search),
                        hintText: '按标题、作者、ID 或目录搜索',
                      ),
                    ),
                    Expanded(
                      child: records.isEmpty
                          ? const Center(child: Text('没有匹配的下载记录'))
                          : ListView.builder(
                              itemCount: records.length,
                              itemBuilder: (_, i) {
                                final r = records[i];
                                return ListTile(
                                  title: Text(
                                    '${r.title} · ${r.scope}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: Text(
                                    '${r.author} · ${r.id} · ${r.date.split(".").first.replaceFirst("T", " ")}\n${r.folder}',
                                    maxLines: 3,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  trailing: IconButton(
                                    tooltip: '打开目录',
                                    icon: const Icon(Icons.folder_open),
                                    onPressed: () => reveal(r.folder),
                                  ),
                                );
                              },
                            ),
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: queue.history.isEmpty
                            ? null
                            : () async {
                                final yes = await showDialog<bool>(
                                  context: context,
                                  builder: (dialog) => AlertDialog(
                                    title: const Text('清空本机下载历史？'),
                                    content: const Text(
                                      '保留原图和队列。清空后无法再按历史中的标题和作者检索。',
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () => Navigator.pop(dialog),
                                        child: const Text('取消'),
                                      ),
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(dialog, true),
                                        child: const Text('清空'),
                                      ),
                                    ],
                                  ),
                                );
                                if (yes == true) queue.clearHistory();
                              },
                        child: const Text('清空下载历史'),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    ),
  );
}

Future<void> compareFolders(
  BuildContext context,
  DuplicateSource source,
  String first,
  String second,
  Future<void> Function(String) reveal,
  Widget Function(String) preview,
) async {
  final cancellation = OperationCancellation();
  final future = source.duplicates(first, second, cancellation);
  try {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('重复图片预览'),
        content: SizedBox(
          width: 660,
          height: 420,
          child: FutureBuilder<List<List<String>>>(
            future: future,
            builder: (_, snapshot) {
              if (snapshot.hasError) {
                return Center(child: Text(snapshot.error.toString()));
              }
              final groups = snapshot.data;
              if (groups == null) {
                return const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [CircularProgressIndicator(), Text('正在比对图片内容…')],
                  ),
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('所选范围内共 ${groups.length} 组相同内容 · 仅读取可访问图片，保留所有文件'),
                  Expanded(
                    child: ListView.builder(
                      itemCount: groups.length,
                      itemBuilder: (_, i) => ExpansionTile(
                        leading: SizedBox.square(
                          dimension: 46,
                          child: preview(groups[i].first),
                        ),
                        initiallyExpanded: i == 0,
                        title: Text('第 ${i + 1} 组 · ${groups[i].length} 张'),
                        children: [
                          for (final path in groups[i])
                            ListTile(
                              title: SelectableText(path),
                              trailing: IconButton(
                                tooltip: '打开所在目录',
                                icon: const Icon(Icons.folder_open),
                                onPressed: () => reveal(File(path).parent.path),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  } finally {
    cancellation.cancel();
  }
}
