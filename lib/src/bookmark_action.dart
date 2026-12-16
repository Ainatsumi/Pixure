import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'pixiv_source.dart';

class BookmarkAction extends StatefulWidget {
  const BookmarkAction({
    required this.work,
    required this.source,
    required this.onLogin,
    required this.onExpired,
    required this.onChanged,
    this.onRead,
    super.key,
  });

  final ValueChanged<PixivBookmark>? onRead;
  final PixivWork work;
  final PixivSource source;
  final VoidCallback onExpired;
  final Future<bool> Function() onLogin;
  final void Function(PixivBookmark before, PixivBookmark after) onChanged;

  @override
  State<BookmarkAction> createState() => _BookmarkActionState();
}

class _BookmarkActionState extends State<BookmarkAction> {
  PixivBookmark? _bookmark;
  Object? _error;
  var _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  Future<void> _read({bool login = false}) => _run(() async {
    if (login && !await widget.onLogin()) return;
    if (mounted) _accept(await widget.source.bookmark(widget.work));
  });

  Future<void> _change(PixivVisibility? visibility) => _run(() async {
    final bookmark = _bookmark!;
    final saved = await widget.source.setBookmark(
      widget.work,
      bookmark,
      visibility,
    );
    _accept(saved);
    if (saved.visibility != visibility) {
      throw const PixivException('收藏状态已变化，请查看当前状态后再试。');
    }
  });

  void _accept(PixivBookmark saved) {
    final previous = _bookmark;
    _bookmark = saved;
    widget.onRead?.call(saved);
    _error = null;
    if (previous != null && previous != saved) {
      widget.onChanged(previous, saved);
    }
  }

  Future<void> _run(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await operation();
    } catch (error) {
      if (mounted && error is PixivException && error.requiresLogin) {
        widget.onExpired();
      }
      if (!mounted) return;
      setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = _bookmark?.visibility;
    final error = _error;
    final login = error is PixivException && error.requiresLogin;
    final label = scope == null ? '收藏' : '已收藏 · ${scope.label}';
    final icon = _busy
        ? const SizedBox.square(
            dimension: 15,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Icon(
            scope == null
                ? Icons.favorite_border_rounded
                : Icons.favorite_rounded,
          );
    if (_busy || login || _bookmark == null) {
      final button = TextButton.icon(
        onPressed: _busy ? null : () => _read(login: login),
        icon: icon,
        label: Text(
          _busy
              ? label
              : login
              ? '登录后收藏'
              : '重试收藏状态',
        ),
      );
      return error == null
          ? button
          : Tooltip(message: error.toString(), child: button);
    }
    final menu = MenuAnchor(
      menuChildren: [
        if (scope == null)
          for (final visibility in PixivVisibility.values)
            MenuItemButton(
              onPressed: () => _change(visibility),
              leadingIcon: Icon(
                visibility == PixivVisibility.private
                    ? Icons.lock_outline_rounded
                    : Icons.public_rounded,
              ),
              child: Text('${visibility.label}收藏'),
            )
        else
          MenuItemButton(
            onPressed: () => _change(null),
            leadingIcon: const Icon(Icons.heart_broken_outlined),
            child: const Text('取消收藏'),
          ),
        if (error != null)
          MenuItemButton(
            onPressed: _read,
            leadingIcon: const Icon(Icons.refresh_rounded),
            child: const Text('刷新收藏状态'),
          ),
      ],
      builder: (context, controller, child) => TextButton.icon(
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
        icon: icon,
        label: Text(label),
      ),
    );
    if (error == null) return menu;
    final message = error.toString();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        menu,
        Tooltip(
          message: message,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 230),
            child: Semantics(
              liveRegion: true,
              child: Text(
                message,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
