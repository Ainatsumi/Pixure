import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'operation_cancellation.dart';
import 'pixiv_source.dart';

/// A cache file holds length-prefixed images followed by the bridge's digest.
class FrameSequence {
  FrameSequence(Uint8List bytes, List<int> delays) {
    final data = ByteData.sublistView(bytes);
    var offset = 0;
    for (final delay in delays) {
      if (delay <= 0 || offset + 4 > bytes.length - 32) {
        throw const FormatException();
      }
      final size = data.getUint32(offset);
      offset += 4;
      if (size == 0 || offset + size > bytes.length - 32) {
        throw const FormatException();
      }
      frames.add(Uint8List.sublistView(bytes, offset, offset + size));
      ends.add((ends.lastOrNull ?? 0) + delay);
      offset += size;
    }
    if (frames.isEmpty || offset != bytes.length - 32) {
      throw const FormatException();
    }
  }

  final frames = <Uint8List>[];
  final ends = <int>[];
  int get duration => ends.last;

  int frameAt(int ms) {
    var low = 0;
    var high = ends.length - 1;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (ms < ends[mid]) {
        high = mid;
      } else {
        low = mid + 1;
      }
    }
    return low;
  }
}

class UgoiraPlayer extends StatefulWidget {
  const UgoiraPlayer({
    super.key,
    required this.source,
    required this.id,
    required this.zoom,
    required this.immersive,
  });
  final UgoiraSource? source;
  final String id;
  final TransformationController zoom;
  final bool immersive;

  @override
  UgoiraPlayerState createState() => UgoiraPlayerState();
}

class UgoiraPlayerState extends State<UgoiraPlayer>
    with SingleTickerProviderStateMixin {
  final _cancel = OperationCancellation();
  late final Ticker _ticker = createTicker(_tick);
  FrameSequence? _sequence;
  ui.Image? _image;
  String? _error;
  int _position = 0;
  int _start = 0;
  int _displayed = -1;
  bool _decoding = false;
  bool _dragging = false;
  bool _playing = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load(false));
  }

  Future<void> _load(bool refresh) async {
    try {
      final source = widget.source;
      if (source == null) throw const PixivException('当前来源不支持动图');
      final data = await source.animation(widget.id, _cancel, refresh: refresh);
      if (!mounted) return;
      final file = File(data.path);
      if (await file.length() > 64 * 1024 * 1024 + 32) {
        throw const FormatException();
      }
      final bytes = await file.readAsBytes();
      if (!mounted) return;
      _sequence = FrameSequence(bytes, data.delays);
      await _decode();
      if (mounted && _error == null) _restart();
    } catch (error) {
      if (mounted) _fail(error);
    }
  }

  void _fail(Object error) {
    _ticker.stop();
    setState(() {
      _error = error is PixivException ? error.message : '动图加载失败，请重新加载';
      _sequence = null;
      _image?.dispose();
      _image = null;
      _displayed = -1;
    });
  }

  void _tick(Duration elapsed) {
    final data = _sequence!;
    final next = (_start + elapsed.inMilliseconds) % data.duration;
    if (_position != next) {
      setState(() => _position = next);
      unawaited(_decode());
    }
  }

  // Keep at most one decoder in flight. A seek supersedes pending frames.
  Future<void> _decode() async {
    final data = _sequence;
    if (_decoding || data == null) return;
    _decoding = true;
    try {
      while (mounted) {
        final index = data.frameAt(_position);
        if (index == _displayed) break;
        final codec = await ui.instantiateImageCodec(data.frames[index]);
        try {
          final frame = await codec.getNextFrame();
          if (!mounted ||
              (!_ticker.isActive && data.frameAt(_position) != index)) {
            frame.image.dispose();
            continue;
          }
          final previous = _image;
          setState(() {
            _image = frame.image;
            _displayed = index;
          });
          previous?.dispose();
        } finally {
          codec.dispose();
        }
      }
    } catch (error) {
      if (mounted) _fail(error);
    } finally {
      _decoding = false;
    }
  }

  void _restart() {
    _ticker.stop();
    _start = _position;
    if (_playing && !_dragging) _ticker.start();
  }

  void toggle() {
    if (_sequence == null) return;
    setState(() => _playing = !_playing);
    _restart();
  }

  void _seek(double value) {
    setState(() => _position = value.round().clamp(0, _sequence!.duration - 1));
    unawaited(_decode());
    if (!_dragging) _restart();
  }

  @override
  void dispose() {
    _cancel.cancel();
    _ticker.dispose();
    _image?.dispose();
    super.dispose();
  }

  String _time(int ms) => '${(ms / 1000).toStringAsFixed(2)}s';

  @override
  Widget build(BuildContext context) {
    final data = _sequence;
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!, textAlign: TextAlign.center),
            TextButton(
              onPressed: () {
                setState(() {
                  _error = null;
                  _position = 0;
                  _dragging = false;
                });
                unawaited(_load(true));
              },
              child: const Text('重新加载动图'),
            ),
          ],
        ),
      );
    }
    if (data == null || _image == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return Column(
      children: [
        Expanded(
          child: SizedBox.expand(
            child: InteractiveViewer(
              transformationController: widget.zoom,
              maxScale: 10,
              child: RawImage(image: _image, fit: BoxFit.contain),
            ),
          ),
        ),
        if (!widget.immersive)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                IconButton(
                  tooltip: _playing ? '暂停动图（空格）' : '播放动图（空格）',
                  onPressed: toggle,
                  icon: Icon(
                    _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  ),
                ),
                Expanded(
                  child: Slider(
                    value: _position.toDouble(),
                    max: data.duration.toDouble(),
                    semanticFormatterCallback: _timeLabel,
                    onChangeStart: (_) {
                      _dragging = true;
                      _ticker.stop();
                    },
                    onChanged: _seek,
                    onChangeEnd: (_) {
                      _dragging = false;
                      _restart();
                    },
                  ),
                ),
                Text(
                  '${_time(_position)} / ${_time(data.duration)}',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              ],
            ),
          ),
      ],
    );
  }

  String _timeLabel(double value) => _time(value.round());
}
