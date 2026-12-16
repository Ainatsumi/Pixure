import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'pixiv_source.dart';
import 'operation_cancellation.dart';

/// Immediate local candidates, with optional debounced Pixiv results.
class PixivSearchField extends StatefulWidget {
  const PixivSearchField({
    super.key,
    required this.controller,
    this.compact = false,
    required this.focus,
    required this.enabled,
    required this.lookingUpArtwork,
    required this.online,
    required this.local,
    required this.blocked,
    required this.isArtworkReference,
    required this.fetchOnline,
    required this.onOnlineChanged,
    required this.onEdited,
    required this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode focus;
  final bool enabled, lookingUpArtwork, online, compact;
  final Iterable<String> local;
  final Set<String> blocked;
  final bool Function(String) isArtworkReference;
  final Future<List<String>> Function(String, OperationCancellation)
  fetchOnline;
  final ValueChanged<bool> onOnlineChanged;
  final VoidCallback onEdited;
  final ValueChanged<String> onSubmitted;

  @override
  State<PixivSearchField> createState() => _PixivSearchFieldState();
}

class _PixivSearchFieldState extends State<PixivSearchField> {
  final _portal = OverlayPortalController();
  final _highlight = GlobalKey();
  final _cache = <String, List<String>>{};
  late TextEditingValue _previous;
  List<String> _remote = const [];
  Timer? _debounce;
  OperationCancellation? _onlineRequest;
  var _revision = 0;
  String? _selected;
  bool _dismissed = false;
  bool _inside = false;

  TextEditingValue get _input => widget.controller.value;
  String get _word => _input.text.trim();
  bool _composing(TextEditingValue value) =>
      value.composing.isValid && !value.composing.isCollapsed;

  @override
  void initState() {
    super.initState();
    _previous = _input;
    widget.controller.addListener(_edited);
  }

  @override
  void didUpdateWidget(PixivSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_edited);
      _previous = _input;
      widget.controller.addListener(_edited);
      _clear();
    }
    if (oldWidget.online != widget.online) {
      _clear();
      if (widget.online && _inside && !_dismissed) _scheduleOnline();
      if (!widget.online) _cache.clear();
    }
    if (oldWidget.enabled && !widget.enabled) _clear();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_edited);
    _debounce?.cancel();
    _onlineRequest?.cancel();
    super.dispose();
  }

  void _clear() {
    _revision++;
    _debounce?.cancel();
    _debounce = null;
    _onlineRequest?.cancel();
    _onlineRequest = null;
    _remote = const [];
    _selected = null;
  }

  void _edited() {
    final input = _input;
    if (_previous.text == input.text &&
        _composing(_previous) == _composing(input)) {
      return; // Caret/selection changes don't restart the query.
    }
    _previous = input;
    setState(() {
      _clear();
      _dismissed = false;
    });
    if (_inside) {
      _portal.show();
      _scheduleOnline();
    }
  }

  void _focusChanged(bool focused) {
    setState(() {
      _inside = focused;
      _dismissed = false;
      if (!focused) _clear();
    });
    if (focused) {
      _portal.show();
    } else {
      _portal.hide();
    }
  }

  void _scheduleOnline() {
    final word = _word;
    if (!widget.enabled ||
        !widget.online ||
        !widget.focus.hasFocus ||
        word.runes.length < 2 ||
        word.length > 80 ||
        widget.isArtworkReference(word) ||
        _composing(_input)) {
      return;
    }
    if (_cache[word] case final cached?) {
      _remote = cached;
      return;
    }
    final revision = _revision;
    bool current() =>
        mounted &&
        revision == _revision &&
        widget.enabled &&
        widget.online &&
        widget.focus.hasFocus;
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      _debounce = null;
      if (!current()) return;
      try {
        final cancellation = _onlineRequest = OperationCancellation();
        final remote = await widget.fetchOnline(word, cancellation);
        if (!current()) return;
        if (_cache.length >= 40) _cache.remove(_cache.keys.first);
        _cache[word] = remote;
        setState(() => _remote = remote);
      } on PixivException {
        // Local candidates remain available after a network failure.
      }
    });
  }

  List<String> get _options {
    final word = _word;
    if (word.isEmpty || widget.isArtworkReference(word)) return const [];
    final query = word.toLowerCase();
    final seen = {query, ...widget.blocked};
    final local = <String>[];
    for (final candidate in widget.local) {
      final normalized = candidate.toLowerCase();
      if (normalized.contains(query) && seen.add(normalized)) {
        local.add(candidate);
        if (local.length == 5) break;
      }
    }
    return [
      ...local,
      ..._remote
          .where((name) => seen.add(name.toLowerCase()))
          .take(8 - local.length),
    ];
  }

  void _close() {
    setState(() {
      _dismissed = true;
      _clear();
    });
    _portal.hide();
  }

  void _submit(String text) {
    _close();
    widget.focus.unfocus();
    widget.onSubmitted(text);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent key) {
    if (_dismissed || _composing(_input) || key is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    if (key.logicalKey == LogicalKeyboardKey.escape) {
      _close();
      widget.focus.requestFocus();
      return KeyEventResult.handled;
    }
    final step = switch (key.logicalKey) {
      LogicalKeyboardKey.arrowDown => 1,
      LogicalKeyboardKey.arrowUp => -1,
      _ => 0,
    };
    final options = _options;
    if (!widget.focus.hasFocus || step == 0 || options.isEmpty) {
      return KeyEventResult.ignored;
    }
    final index = _selected == null
        ? (step > 0 ? -1 : options.length)
        : options.indexOf(_selected!);
    setState(() {
      _selected = options[(index + step).clamp(0, options.length - 1)];
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_highlight.currentContext case final target?) {
        Scrollable.ensureVisible(
          target,
          alignmentPolicy: step > 0
              ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
              : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        );
      }
    });
    return KeyEventResult.handled;
  }

  Widget _popup(BuildContext context, OverlayChildLayoutInfo info) {
    final word = _word;
    if (!widget.enabled || _dismissed) return const SizedBox.shrink();
    final field = MatrixUtils.transformRect(
      info.childPaintTransform,
      Offset.zero & info.childSize,
    );
    final top = field.bottom + 4;
    final available =
        info.overlaySize.height -
        MediaQuery.viewInsetsOf(context).bottom -
        top -
        8;
    if (available < 85 || field.width <= 0) return const SizedBox.shrink();
    final options = _options;
    return Align(
      alignment: Alignment.topLeft,
      child: Padding(
        padding: EdgeInsets.only(left: field.left, top: top),
        child: ConstrainedBox(
          constraints: BoxConstraints.tightFor(width: field.width)
              .copyWith(maxHeight: math.min(356, available)),
          child: TextFieldTapRegion(
            child: Material(
              elevation: 10,
              color: Theme.of(context).colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(14),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (options.isNotEmpty) ...[
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final option in options)
                              Ink(
                                key: _selected == option ? _highlight : null,
                                color: _selected == option
                                    ? Theme.of(context)
                                          .colorScheme
                                          .secondaryContainer
                                    : null,
                                child: InkWell(
                                  canRequestFocus: false,
                                  onTap: () {
                                    if (word == _word) _submit(option);
                                  },
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 16,
                                      vertical: 10,
                                    ),
                                    child: Text(
                                      option,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const Divider(height: 1),
                  ],
                  SwitchListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                    title: const Text('Pixiv 在线联想'),
                    subtitle: const Text('在线联想会将输入词发送到 Pixiv'),
                    value: widget.online,
                    onChanged: (enabled) {
                      widget.focus.requestFocus();
                      widget.onOnlineChanged(enabled);
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    onFocusChange: _focusChanged,
    onKeyEvent: _onKey,
    child: OverlayPortal.overlayChildLayoutBuilder(
      controller: _portal,
      overlayChildBuilder: _popup,
      child: TextField(
        controller: widget.controller,
        focusNode: widget.focus,
        enabled: widget.enabled,
        onChanged: (_) => widget.onEdited(),
        onTap: () {
          if (_dismissed) {
            setState(() => _dismissed = false);
            _portal.show();
          }
        },
        onEditingComplete: () {},
        onSubmitted: (text) =>
            _submit(_options.contains(_selected) ? _selected! : text),
        decoration: InputDecoration(
          hintText: widget.compact
              ? '搜索 Pixiv / 链接 / ID'
              : '搜索 Pixiv，或输入作品链接 / ID',
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: !widget.lookingUpArtwork
              ? null
              : const Center(
                  widthFactor: 1,
                  child: SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
        ),
      ),
    ),
  );
}
