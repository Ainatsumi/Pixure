import 'dart:io';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pixure/src/personal_library.dart';
import 'package:pixure/src/pixiv_source.dart';

const work = PixivWork(
  id: '12345',
  title: 'sample',
  author: 'artist',
  width: 40,
  height: 50,
  pageCount: 4,
  cover: (url: '', fallback: ''),
);

class DelayedIdentity extends Fake implements PixivSource {
  final response = Completer<String>();
  @override
  Future<String> accountId() => response.future;
}

void main() {
  test(
    'Account libraries survive restart and activity clearing preserves lists',
    () async {
      final dir = await Directory.systemTemp.createTemp('pixure-personal-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/personal.json');
      final shelf = await PersonalLibrary.load(file);
      shelf.select('1');
      await shelf.toggle(work, 0);
      await shelf.viewed(work, 0, opened: true);
      await shelf.viewed(work, 2, opened: false);
      shelf.select('2');
      expect(shelf.current!.later, isEmpty);
      expect(shelf.current!.today, 0);
      await shelf.viewed(work, 1, opened: true);
      final restored = await PersonalLibrary.load(file);
      restored.select('1');
      expect(restored.current!.later[work.id]!.page, 2);
      expect(restored.current!.visits, 1);
      expect(restored.current!.today, 1);
      await restored.clearActivity();
      final cleared = await PersonalLibrary.load(file);
      cleared.select('1');
      expect(cleared.current!.later[work.id]!.page, 0);
      expect(cleared.current!.visits, 0);
      cleared.select('2');
      expect(cleared.current!.visits, 0);
      expect(cleared.current!.later, isEmpty);
    },
  );
  test('A late account response cannot cross identities', () async {
    final src = DelayedIdentity();
    final shelf = PersonalLibrary()..identify(src);
    final visit = shelf.viewed(work, 1, opened: true);
    shelf.select('2');
    src.response.complete('1');
    await visit;
    expect(shelf.owner, '2');
    expect(shelf.current!.visits, 0);
  });
  test('Restricted works do not enter the shelf or stats', () async {
    final shelf = PersonalLibrary()..select('guest');
    final hidden = PixivWork.fromJson({
      ...work.toHistoryJson(),
      'restricted': true,
    });
    await shelf.toggle(hidden, 0);
    await shelf.viewed(hidden, 0, opened: true);
    expect(shelf.current!.later, isEmpty);
    expect(shelf.current!.visits, 0);
  });
}
