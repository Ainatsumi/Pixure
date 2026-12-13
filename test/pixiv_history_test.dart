import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pixure/src/pixiv_history.dart';
import 'package:pixure/src/pixiv_source.dart';

PixivWork work(String id) => PixivWork(
  id: id,
  title: '作品 $id',
  author: '示例作者',
  width: 800,
  height: 1000,
  pageCount: 4,
  cover: (url: 'demo', fallback: ''),
);

void main() {
  test('History keeps the newest visits and clears across restarts', () async {
    final directory = await Directory.systemTemp.createTemp('pixure-history-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/history.json');
    final history = await PixivHistory.load(file: file);
    await Future.wait([
      history.record(work('301'), 0),
      history.record(work('302'), 1),
      history.record(work('301'), 3),
    ]);

    final reopened = await PixivHistory.load(file: file);
    expect(reopened.entries.map((visit) => visit.work.id), ['301', '302']);
    expect(reopened.lastPage('301'), 3);
    expect(reopened.lastPage('302'), 1);
    expect(reopened.entries.first.work.title, '作品 301');

    await reopened.clear();
    expect((await PixivHistory.load(file: file)).entries, isEmpty);

    await reopened.record(work('301'), 1);
    await Future.wait([reopened.clear(), reopened.record(work('302'), 1)]);
    expect((await PixivHistory.load(file: file)).entries.single.work.id, '302');
  });
}
