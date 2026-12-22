import 'package:material_ui/material_ui.dart';

import 'gallery_layouts.dart';
import 'gallery_image.dart';
import 'gallery_entry.dart';
import 'pixiv_source.dart';

class GallerySidebar extends StatelessWidget {
  const GallerySidebar({
    super.key,
    required this.compact,
    required this.local,
    required this.kind,
    required this.onSource,
    required this.onFeed,
    required this.onDiscover,
    required this.onCenter,
    required this.onQueue,
    required this.onSettings,
    required this.rankingMenu,
    required this.onCollapse,
    required this.busy,
  });

  final bool compact, local, busy;
  final PixivFeedKind kind;
  final ValueChanged<GallerySource> onSource;
  final ValueChanged<PixivFeedKind> onFeed;
  final VoidCallback onDiscover, onQueue, onSettings, onCenter;
  final VoidCallback? onCollapse;
  final Widget Function(Widget Function(VoidCallback) button) rankingMenu;

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).colorScheme;
    final accent = palette.primary;
    Widget item(
      String label,
      IconData icon,
      VoidCallback? action, {
      bool active = false,
    }) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Tooltip(
          message: label,
          child: Material(
            color: active ? accent.withValues(alpha: .16) : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: action,
              child: SizedBox(
                height: 42,
                child: Row(
                  mainAxisAlignment: compact
                      ? MainAxisAlignment.center
                      : MainAxisAlignment.start,
                  children: [
                    if (!compact) const SizedBox(width: 14),
                    Icon(
                      icon,
                      size: 20,
                      color: active ? accent : palette.onSurfaceVariant,
                    ),
                    if (!compact) ...[
                      const SizedBox(width: 13),
                      Text(
                        label,
                        style: TextStyle(
                          color: active ? accent : palette.onSurfaceVariant,
                          fontSize: 14,
                          fontWeight: active
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget feed(String label, IconData icon, PixivFeedKind value) => item(
      label,
      icon,
      busy ? null : () => onFeed(value),
      active: !local && kind == value,
    );
    Widget group(String text) => compact
        ? const Divider(height: 20)
        : Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 0, 10),
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12,
                letterSpacing: 1.8,
                color: palette.onSurfaceVariant.withValues(alpha: .7),
              ),
            ),
          );
    return Container(
      width: compact ? 70 : 178,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: const Alignment(.2, -.28),
          colors: [
            Color.alphaBlend(
              accent.withValues(alpha: .13),
              palette.surfaceContainer,
            ),
            palette.surfaceContainer,
          ],
        ),
        border: Border(right: BorderSide(color: palette.outlineVariant)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(compact ? 8 : 18, 16, 8, 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (!compact || onCollapse == null)
                  Image.asset('assets/pixure.png', width: 34, height: 34),
                if (!compact) ...[
                  const SizedBox(width: 10),
                  const Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Pixure',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -.9,
                        ),
                      ),
                    ),
                  ),
                ],
                if (onCollapse != null)
                  IconButton(
                    tooltip: compact ? '展开侧栏' : '收起侧栏',
                    onPressed: onCollapse,
                    icon: Icon(
                      compact ? Icons.menu_rounded : Icons.menu_open_rounded,
                      size: 20,
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 11),
              child: Column(
                key: const ValueKey('pixiv-personal-navigation'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (local)
                    item(
                      'Pixiv',
                      Icons.arrow_back_rounded,
                      () => onSource(GallerySource.pixiv),
                    )
                  else
                    group('探索'),
                  feed(
                    '为你推荐',
                    Icons.auto_awesome_outlined,
                    PixivFeedKind.recommendations,
                  ),
                  item('发现', Icons.explore_outlined, busy ? null : onDiscover),
                  rankingMenu(
                    (open) => item(
                      '榜单',
                      Icons.emoji_events_outlined,
                      busy ? null : open,
                      active: !local && kind.rankingLabel != null,
                    ),
                  ),
                  feed(
                    '关注动态',
                    Icons.dynamic_feed_outlined,
                    PixivFeedKind.followUpdates,
                  ),
                  group('资料库'),
                  item(
                    '个人中心',
                    Icons.account_circle_outlined,
                    busy ? null : onCenter,
                  ),
                  feed(
                    '我的收藏',
                    Icons.favorite_border_rounded,
                    PixivFeedKind.bookmarks,
                  ),
                  feed(
                    '我的关注',
                    Icons.people_outline_rounded,
                    PixivFeedKind.following,
                  ),
                  feed('最近浏览', Icons.history_rounded, PixivFeedKind.history),
                  item(
                    '本地图库',
                    Icons.folder_open_rounded,
                    () => onSource(GallerySource.local),
                    active: local,
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(11, 4, 11, 10),
            child: Column(
              children: [
                const Divider(height: 16),
                item('下载队列', Icons.downloading_rounded, onQueue),
                item('设置', Icons.settings_outlined, onSettings),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class GallerySettings extends StatelessWidget {
  const GallerySettings({
    super.key,
    required this.layouts,
    required this.save,
    required this.directory,
    this.cache,
    this.runtime,
    this.network,
    this.about,
  });
  final GalleryLayouts layouts;
  final ValueChanged<Future<void>> save;
  final VoidCallback directory;
  final VoidCallback? cache, runtime, network, about;
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: layouts,
      builder: (context, _) {
        final palette = Theme.of(context).colorScheme;
        Widget option(
          IconData icon,
          String label,
          GalleryOption key, {
          bool inverse = false,
          String? explanation,
        }) => SwitchListTile(
          secondary: Icon(icon, color: palette.primary),
          title: Text(label),
          subtitle: explanation == null ? null : Text(explanation),
          value: layouts.enabled(key) != inverse,
          onChanged: (_) => save(layouts.change(key)),
        );
        return AlertDialog(
          title: const Text('设置'),
          scrollable: true,
          content: SizedBox(
            width: 436,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: Icon(
                          Icons.palette_outlined,
                          color: palette.primary,
                        ),
                        title: const Text('主题色'),
                        trailing: DropdownButton<int>(
                          value: layouts.accent,
                          items: const [
                            DropdownMenuItem(value: 0, child: Text('星紫')),
                            DropdownMenuItem(value: 1, child: Text('樱粉')),
                            DropdownMenuItem(value: 2, child: Text('薄荷')),
                          ],
                          onChanged: (value) {
                            if (value != null) save(layouts.setAccent(value));
                          },
                        ),
                      ),
                      option(
                        Icons.grid_view_rounded,
                        '紧凑排列',
                        GalleryOption.compact,
                      ),
                      option(
                        Icons.playlist_add_rounded,
                        '接近底部时自动加载',
                        GalleryOption.manualPaging,
                        inverse: true,
                      ),
                      option(
                        Icons.title_rounded,
                        '显示作品标题与作者',
                        GalleryOption.hideTitles,
                        inverse: true,
                      ),
                      option(
                        Icons.panorama_outlined,
                        '推荐页精选横幅',
                        GalleryOption.hideFeature,
                        inverse: true,
                      ),
                      option(
                        Icons.info_outline_rounded,
                        '看图时展开作品信息',
                        GalleryOption.hideInfo,
                        inverse: true,
                      ),
                      option(
                        Icons.bolt_outlined,
                        '预加载相邻作品',
                        GalleryOption.preloadAdjacent,
                        explanation: '当前大图显示后，后台请求前后各一张 Pixiv 单页预览。私密浏览时不启用。',
                      ),
                    ],
                  ),
                ),
                Card(
                  child: ListTile(
                    leading: Icon(
                      Icons.folder_open_rounded,
                      color: palette.primary,
                    ),
                    title: const Text('原图保存位置'),
                    subtitle: const Text('选择默认或临时下载目录'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: directory,
                  ),
                ),
                if (cache != null)
                  Card(
                    child: ListTile(
                      leading: Icon(
                        Icons.storage_rounded,
                        color: palette.primary,
                      ),
                      title: const Text('预览缓存'),
                      subtitle: const Text('按类别查看占用、限制容量或清理'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: cache,
                    ),
                  ),
                if (network != null)
                  Card(
                    child: ListTile(
                      leading: Icon(
                        Icons.public_rounded,
                        color: palette.primary,
                      ),
                      title: const Text('网络'),
                      subtitle: const Text('代理设置与连通性检测'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: network,
                    ),
                  ),
                if (about != null)
                  Card(
                    child: ListTile(
                      leading: Icon(
                        Icons.info_outline_rounded,
                        color: palette.primary,
                      ),
                      title: const Text('关于'),
                      subtitle: const Text('版本、发布说明和手动更新'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: about,
                    ),
                  ),
                if (runtime != null)
                  Card(
                    child: ListTile(
                      leading: Icon(
                        Icons.build_circle_outlined,
                        color: palette.primary,
                      ),
                      title: const Text('运行环境'),
                      subtitle: const Text('检查 Python、Pillow、Edge 和桥接'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: runtime,
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('完成'),
            ),
          ],
        );
      },
    );
  }
}

class FeaturedArt extends StatefulWidget {
  const FeaturedArt({
    super.key,
    required this.works,
    required this.picture,
    required this.open,
  });
  final List<PixivWork> works;
  final GalleryPicture Function(PixivWork) picture;
  final ValueChanged<PixivWork> open;
  @override
  State<FeaturedArt> createState() => _FeaturedArtState();
}

class _FeaturedArtState extends State<FeaturedArt> {
  int index = 0;
  @override
  Widget build(BuildContext context) {
    final works = widget.works;
    final work = works[index % works.length];
    final theme = Theme.of(context);
    return SizedBox(
      height: 186,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(19),
        child: Stack(
          fit: StackFit.expand,
          children: [
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 280),
              child: GalleryImage(
                key: ValueKey(work.id),
                picture: widget.picture(work),
                fit: BoxFit.cover,
                decodeWidth: 1200,
              ),
            ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Color(0xfa151224),
                    Color(0x93171222),
                    Color(0x20191223),
                  ],
                  stops: [0, .39, 1],
                ),
              ),
            ),
            Material(
              color: Colors.transparent,
              child: InkWell(onTap: () => widget.open(work)),
            ),
            Positioned(
              left: 24,
              top: 20,
              right: 28,
              child: IgnorePointer(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'P I X U R E   /   推荐精选',
                      style: TextStyle(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 9),
                    Text(
                      work.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      work.author,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white70),
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              left: 22,
              bottom: 15,
              right: 16,
              child: Row(
                children: [
                  FilledButton.icon(
                    onPressed: () => widget.open(work),
                    icon: const Icon(Icons.north_east_rounded, size: 16),
                    label: const Text('查看作品'),
                  ),
                  const Spacer(),
                  if (works.length > 1)
                    Material(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(24),
                      child: Row(
                        children: [
                          IconButton(
                            onPressed: () => setState(
                              () => index = (index - 1) % works.length,
                            ),
                            tooltip: '上一幅精选',
                            icon: const Icon(Icons.chevron_left_rounded),
                          ),
                          Text(
                            '${index % works.length + 1} / ${works.length}',
                            style: const TextStyle(fontSize: 12),
                          ),
                          IconButton(
                            onPressed: () => setState(
                              () => index = (index + 1) % works.length,
                            ),
                            tooltip: '下一幅精选',
                            icon: const Icon(Icons.chevron_right_rounded),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
