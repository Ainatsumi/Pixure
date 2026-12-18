import 'package:material_ui/material_ui.dart';

import 'download_queue.dart';
import 'download_tools.dart';
import 'pixiv_source.dart';

/// Presentation for the same download queue in the shelf and the modal dialog.
class GalleryDownloads {
  const GalleryDownloads({
    required this.queue,
    required this.changes,
    required this.canDownload,
    required this.hidden,
    required this.dismiss,
    required this.retry,
    required this.relocate,
    required this.reveal,
  });

  final DownloadQueue queue;
  final Listenable changes;
  final bool Function() canDownload, hidden;
  final VoidCallback dismiss;
  final Future<void> Function(DownloadTask) retry;
  final Future<void> Function(DownloadTask, BuildContext) relocate;
  final Future<void> Function(String) reveal;

  void show(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Row(
          children: [
            const Expanded(child: Text('下载队列')),
            TextButton.icon(
              onPressed: () => downloadTools(context, queue, reveal),
              icon: const Icon(Icons.history),
              label: const Text('历史与命名'),
            ),
          ],
        ),
        content: SizedBox(
          width: 660,
          height: 420,
          child: ListenableBuilder(
            listenable: Listenable.merge([queue, changes]),
            builder: (context, _) => Column(
              children: [
                if (queue.saveFailed) const Text('队列读写异常，重启后可能无法恢复全部任务。'),
                Expanded(
                  child: queue.tasks.isEmpty
                      ? const Center(child: Text('暂无下载任务'))
                      : ListView.separated(
                          itemCount: queue.tasks.length,
                          separatorBuilder: (_, _) => const Divider(),
                          itemBuilder: (_, i) => _taskRow(
                            queue.tasks[i],
                            inQueue: true,
                            anchor: context,
                          ),
                        ),
                ),
              ],
            ),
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
  }

  Widget status() => ListenableBuilder(
    listenable: Listenable.merge([changes, queue]),
    builder: (context, _) {
      final task =
          queue.current ??
          queue.tasks
              .where((t) => t.state == DownloadState.failed)
              .firstOrNull ??
          queue.tasks.lastOrNull;
      if (task == null || hidden()) return const SizedBox.shrink();
      return _taskRow(task, anchor: context);
    },
  );

  Widget _taskRow(
    DownloadTask task, {
    bool inQueue = false,
    required BuildContext anchor,
  }) {
    final running = task == queue.current;
    final canPause =
        task.state == DownloadState.running ||
        task.state == DownloadState.waiting;
    final canCancel =
        task.state != DownloadState.saved &&
        task.state != DownloadState.cancelling;
    final canRelocate =
        task.state == DownloadState.failed ||
        task.state == DownloadState.paused;
    final error = task.error;
    final progress = task.progress;
    final folder = task.savedFolder ?? progress.folder;
    final scope = task.scope;
    final count = progress.total > 0
        ? ' · ${progress.done}/${progress.total} 页'
        : '';
    final status = task.label;
    final actions = <(String, VoidCallback?)>[
      if (!inQueue) ('下载队列 · ${queue.tasks.length}', () => show(anchor)),
      if (task.state == DownloadState.paused)
        (
          task.needsLogin ? '验证账号并继续' : '继续',
          canDownload() ? () => retry(task) : null,
        ),
      if (error is PixivException && error.code == 'exists')
        (
          '另存副本',
          canDownload()
              ? () {
                  task.saveCopy = true;
                  retry(task);
                }
              : null,
        ),
      if (error != null)
        (
          error is PixivException && error.code == 'exists'
              ? '重新核验'
              : (error is PixivException && error.requiresLogin)
              ? '登录后重试下载'
              : '重试下载',
          canDownload() ? () => retry(task) : null,
        ),
      if (canPause) ('暂停', () => queue.pause(task)),
      if (canRelocate)
        ('改目录重试', canDownload() ? () => relocate(task, anchor) : null),
      if (canCancel) ('取消下载', () => queue.cancel(task)),
      if (folder != null && !running && (error == null || progress.done > 0))
        ('打开文件夹', () => reveal(folder)),
    ];

    final theme = Theme.of(anchor);
    return Material(
      color: theme.colorScheme.surfaceContainer,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 520;
          return Padding(
            padding: compact
                ? const EdgeInsets.fromLTRB(12, 6, 8, 7)
                : const EdgeInsets.fromLTRB(24, 8, 16, 9),
            child: Row(
              children: [
                Icon(
                  error == null
                      ? Icons.download_rounded
                      : Icons.error_outline_rounded,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '$status · ${task.work.title} · $scope$count',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (error != null)
                        Tooltip(
                          message: error.toString(),
                          child: Text(
                            error.toString(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: theme.colorScheme.error),
                          ),
                        ),
                      if (folder != null)
                        Tooltip(
                          message: folder,
                          child: Text(
                            folder,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      if (running) ...[
                        const SizedBox(height: 4),
                        LinearProgressIndicator(
                          value: progress.total == 0
                              ? null
                              : progress.done / progress.total,
                        ),
                      ],
                    ],
                  ),
                ),
                if (compact && actions.isNotEmpty)
                  MenuAnchor(
                    menuChildren: [
                      for (final (label, action) in actions)
                        MenuItemButton(onPressed: action, child: Text(label)),
                    ],
                    builder: (context, menu, _) => IconButton(
                      tooltip: '下载操作',
                      onPressed: menu.open,
                      icon: const Icon(Icons.more_horiz_rounded),
                    ),
                  )
                else
                  for (final (label, action) in actions)
                    TextButton(onPressed: action, child: Text(label)),

                if (!running && (!inQueue || task.state == DownloadState.saved))
                  IconButton(
                    onPressed: inQueue ? () => queue.remove(task) : dismiss,
                    tooltip: inQueue ? '移除记录，保留文件' : '关闭下载状态',
                    icon: const Icon(Icons.close_rounded),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}
