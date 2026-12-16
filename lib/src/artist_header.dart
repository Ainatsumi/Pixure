import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'pixiv_source.dart';

class ArtistHeader extends StatefulWidget {
  const ArtistHeader({
    super.key,
    required this.id,
    required this.change,
    required this.source,
    required this.onLogin,
    required this.onExpired,
    required this.onOwnerRead,
    required this.onChanged,
    required this.avatar,
  });

  final String id;
  final ArtistProfile? change;
  final PixivSource source;
  final VoidCallback onExpired;
  final Future<bool> Function() onLogin;
  final ValueChanged<ArtistProfile> onChanged;
  final ValueChanged<String?> onOwnerRead;
  final Widget Function(PixivArtist, double) avatar;

  @override
  State<ArtistHeader> createState() => _ArtistHeaderState();
}

class _ArtistHeaderState extends State<ArtistHeader> {
  ArtistProfile? profile;
  Object? error;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_request());
  }

  @override
  void didUpdateWidget(ArtistHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    final change = widget.change;
    if (change != null &&
        !identical(oldWidget.change, change) &&
        widget.id == change.artist.id &&
        profile?.owner == change.owner) {
      profile = change;
      error = null;
    }
  }

  Future<void> _request({bool write = false, PixivVisibility? scope}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    final changed = widget.onChanged;
    try {
      final result = write
          ? await widget.source.setFollow(profile!, scope)
          : await widget.source.profile(widget.id);
      if (write) changed(result);
      if (mounted && !write) widget.onOwnerRead(result.owner);
      if (mounted) setState(() => profile = result);
    } catch (e) {
      if (mounted && e is PixivException && e.requiresLogin) widget.onExpired();
      if (mounted) setState(() => error = e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _unfollow(ArtistProfile value) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('取消关注？'),
        content: Text('取消关注「${value.artist.title}」后，关注动态将不再显示该作者的新作品。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('保留关注'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认取消关注'),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true && profile == value) {
      await _request(write: true);
    }
  }

  Widget _action() {
    final value = profile;
    if (busy) {
      return const SizedBox.square(
        dimension: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    if (error != null) {
      final login =
          error is PixivException && (error as PixivException).requiresLogin;
      return Tooltip(
        message: error.toString(),
        child: OutlinedButton.icon(
          icon: const Icon(Icons.error_outline_rounded),
          onPressed: login ? widget.onLogin : () => _request(),
          label: Text(login ? '重新登录' : '重读关注状态'),
        ),
      );
    }
    if (value == null || value.owner == null) {
      return OutlinedButton(
        onPressed: widget.onLogin,
        child: const Text('登录后关注'),
      );
    }
    if (value.owner == widget.id) return const Text('我的主页');
    if (value.followed) {
      return OutlinedButton.icon(
        onPressed: () => _unfollow(value),
        icon: const Icon(Icons.check_rounded),
        label: const Text('已关注'),
      );
    }
    return MenuAnchor(
      menuChildren: [
        for (final scope in PixivVisibility.values)
          MenuItemButton(
            onPressed: () => _request(write: true, scope: scope),
            leadingIcon: Icon(
              scope == PixivVisibility.private
                  ? Icons.lock_outline
                  : Icons.public,
            ),
            child: Text('${scope.label}关注'),
          ),
      ],
      builder: (context, controller, _) => FilledButton.icon(
        onPressed: controller.open,
        icon: const Icon(Icons.person_add_alt_1_rounded),
        label: const Text('关注'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final value = profile;
    return Card(
      margin: const EdgeInsets.fromLTRB(24, 0, 24, 14),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            if (value != null) ...[
              widget.avatar(value.artist, 24),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    value?.artist.title ?? (busy ? '正在读取作者资料…' : '作者资料读取失败'),
                    style: Theme.of(context).textTheme.titleMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (value != null && value.bio.isNotEmpty)
                    Text(
                      value.bio,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  if (error != null)
                    Text(
                      error.toString(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                ],
              ),
            ),
            if (value != null && value.bio.isNotEmpty)
              TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: Text(value.artist.title),
                    content: SizedBox(
                      width: 460,
                      child: SingleChildScrollView(
                        child: SelectableText(value.bio),
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('关闭'),
                      ),
                    ],
                  ),
                ),
                child: const Text('简介'),
              ),
            const SizedBox(width: 10),
            _action(),
          ],
        ),
      ),
    );
  }
}
