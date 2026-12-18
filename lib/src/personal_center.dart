import 'package:material_ui/material_ui.dart';

import 'personal_library.dart';
import 'pixiv_source.dart';

enum CenterAction { login, refresh }

class PersonalCenter extends StatelessWidget {
  const PersonalCenter({
    super.key,
    required this.library,
    required this.source,
    required this.avatar,
    required this.cover,
    required this.hidden,
    required this.remove,
    required this.onAccount,
  });

  final PersonalLibrary library;
  final PixivSource source;
  final Widget Function(PixivArtist, double) avatar;
  final Widget Function(PixivWork) cover;
  final bool Function(PixivWork) hidden;
  final Future<void> Function(PixivWork) remove;
  final ValueChanged<String?> onAccount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = theme.colorScheme;
    void choose(Object action) => Navigator.pop(context, action);
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      backgroundColor: palette.surfaceContainer,
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 660,
        height: 720,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text('个人中心', style: theme.textTheme.titleLarge),
                  ),
                  IconButton(
                    tooltip: '刷新账号',
                    onPressed: () => choose(CenterAction.refresh),
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                  IconButton(
                    tooltip: '关闭个人中心',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListenableBuilder(
                listenable: library,
                builder: (context, _) {
                  final data = library.current;
                  final owner = library.owner;
                  final guest = owner == 'guest';
                  final items =
                      data?.later.values
                          .where((v) => !hidden(v.work))
                          .toList()
                          .reversed
                          .toList() ??
                      <SavedReading>[];
                  return ListView(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                    children: [
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              palette.primary.withValues(alpha: .22),
                              palette.surfaceContainerHigh,
                            ],
                          ),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (library.resolving)
                                const LinearProgressIndicator()
                              else if (owner == null || guest)
                                ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: const CircleAvatar(
                                    child: Icon(Icons.person_outline_rounded),
                                  ),
                                  title: Text(guest ? '本机游客' : '暂未确认账号'),
                                  subtitle: Text(
                                    guest ? '登录后切换到个人列表' : '刷新账号或使用 Edge 登录',
                                  ),
                                )
                              else
                                _ProfileCard(
                                  key: ValueKey(owner),
                                  owner: owner,
                                  source: source,
                                  avatar: avatar,
                                  onAccount: onAccount,
                                ),
                              Wrap(
                                spacing: 12,
                                runSpacing: 6,
                                children: [
                                  TextButton.icon(
                                    onPressed: () => choose(CenterAction.login),
                                    icon: const Icon(
                                      Icons.switch_account_rounded,
                                    ),
                                    label: Text(
                                      guest || owner == null
                                          ? '在 Edge 登录'
                                          : '切换账号',
                                    ),
                                  ),
                                  if (data != null)
                                    TextButton.icon(
                                      onPressed: () =>
                                          choose(PixivFeedKind.history),
                                      icon: const Icon(Icons.history_rounded),
                                      label: const Text('最近浏览'),
                                    ),
                                ],
                              ),
                              if (data != null) ...[
                                const Divider(),
                                Row(
                                  children: [
                                    for (final metric in [
                                      ('今日打开', data.today),
                                      ('累计打开', data.visits),
                                      ('其中动图', data.animations),
                                    ])
                                      Expanded(
                                        child: Column(
                                          children: [
                                            Text(
                                              '${metric.$2}',
                                              style: theme
                                                  .textTheme
                                                  .headlineSmall
                                                  ?.copyWith(
                                                    color: palette.primary,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                            ),
                                            Text(
                                              metric.$1,
                                              style: theme.textTheme.bodySmall,
                                            ),
                                          ],
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  '仅统计当前身份在本机打开作品的次数，翻页和私密浏览不计入。最近浏览由本机账号共用。',
                                  style: theme.textTheme.bodySmall,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          for (final item in [
                            (
                              PixivFeedKind.bookmarks,
                              '我的收藏',
                              Icons.favorite_border_rounded,
                            ),
                            (
                              PixivFeedKind.following,
                              '我的关注',
                              Icons.people_outline_rounded,
                            ),
                            (
                              PixivFeedKind.followUpdates,
                              '关注动态',
                              Icons.dynamic_feed_rounded,
                            ),
                          ])
                            OutlinedButton.icon(
                              onPressed: () => choose(item.$1),
                              icon: Icon(item.$3),
                              label: Text(item.$2),
                            ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      Text(
                        '稍后再看 · ${items.length}',
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      if (library.unreadable)
                        const Text('个人数据文件无法读取，已停止写入，请检查本机数据目录。')
                      else if (data != null && items.isEmpty)
                        const Text('在图库右键作品，或点击看图页的时钟图标添加。'),
                      if (data != null && items.length < data.later.length)
                        const Text('已隐藏命中屏蔽标签的作品。'),
                      for (final entry in items)
                        Card(
                          color: palette.surfaceContainerHigh,
                          child: ListTile(
                            leading: ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: SizedBox.square(
                                dimension: 48,
                                child: cover(entry.work),
                              ),
                            ),
                            title: Text(
                              entry.work.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              entry.work.pageCount > 1
                                  ? '续看第 ${entry.page + 1} 页 · ${entry.work.author}'
                                  : entry.work.author,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: () => choose(entry),
                            trailing: IconButton(
                              tooltip: '移出稍后再看',
                              onPressed: () => remove(entry.work),
                              icon: const Icon(
                                Icons.remove_circle_outline_rounded,
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProfileCard extends StatefulWidget {
  const _ProfileCard({
    super.key,
    required this.owner,
    required this.source,
    required this.avatar,
    required this.onAccount,
  });
  final String owner;
  final PixivSource source;
  final Widget Function(PixivArtist, double) avatar;
  final ValueChanged<String?> onAccount;
  @override
  State<_ProfileCard> createState() => _ProfileCardState();
}

class _ProfileCardState extends State<_ProfileCard> {
  late final Future<ArtistProfile> _profile = _read();

  Future<ArtistProfile> _read() async {
    final profile = await widget.source.profile(widget.owner);
    if (mounted && profile.owner != widget.owner) {
      widget.onAccount(profile.owner);
    }
    if (profile.owner != widget.owner || profile.artist.id != widget.owner) {
      throw const PixivException('账号已变化');
    }
    return profile;
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<ArtistProfile>(
    future: _profile,
    builder: (context, snapshot) {
      final value = snapshot.data;
      return ListTile(
        contentPadding: EdgeInsets.zero,
        leading: value == null
            ? const CircleAvatar(child: Icon(Icons.person))
            : widget.avatar(value.artist, 28),
        title: Text(
          value?.artist.title ?? (snapshot.hasError ? '资料读取失败，请刷新' : '正在读取资料…'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          [
            'Pixiv ID  ${widget.owner}',
            if (value != null && value.bio.isNotEmpty) value.bio,
          ].join('\n'),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
      );
    },
  );
}
