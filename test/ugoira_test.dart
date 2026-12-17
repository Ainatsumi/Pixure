import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pixure/src/ugoira_player.dart';
import 'package:pixure/src/pixiv_source.dart';

void main() {
  final bytes = Uint8List.fromList([
    0,
    0,
    0,
    1,
    3,
    0,
    0,
    0,
    2,
    4,
    5,
    ...List.filled(32, 0),
  ]);
  test('Ugoira respects unequal frame durations and exact seek boundaries', () {
    final frames = FrameSequence(bytes, [80, 320]);
    expect(frames.duration, 400);
    expect(frames.frames.last, [4, 5]);
    expect([0, 79, 80, 399].map(frames.frameAt), [0, 0, 1, 1]);
  });
  test('Ugoira rejects truncated frames or missing delays', () {
    expect(() => FrameSequence(bytes, [80]), throwsFormatException);
    expect(() => FrameSequence(bytes, [80, 0]), throwsFormatException);
    expect(
      () => FrameSequence(bytes.sublist(0, 42), [80, 320]),
      throwsFormatException,
    );
  });
  test('History keeps the animation badge', () {
    const work = PixivWork(
      id: '12345',
      title: 'sample',
      author: 'artist',
      width: 1,
      height: 1,
      pageCount: 1,
      cover: (url: '', fallback: ''),
      animated: true,
    );
    expect(PixivWork.fromJson(work.toHistoryJson()).animated, isTrue);
  });
}
