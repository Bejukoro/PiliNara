import 'dart:io';

import 'package:PiliPlus/pages/article/offline/store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temporary;
  late OfflineArticleStore store;
  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('offline-article-');
    store = OfflineArticleStore(root: temporary);
  });
  tearDown(() async => temporary.delete(recursive: true));

  test('saves and lists a snapshot, preserves it when an update fails', () async {
    await store.save(
      id: 'cv123',
      title: '原始标题',
      markdown: '# 正文',
      paragraphs: ['正文'],
    );
    expect((await store.list()).single['title'], '原始标题');
    await expectLater(
      store.save(
        id: 'cv123',
        title: '新标题',
        markdown: '![](<file:///forbidden>)',
        paragraphs: ['新正文'],
      ),
      throwsStateError,
    );
    final saved = await store.read('cv123');
    expect(saved['title'], '原始标题');
    expect(saved['paragraphs'], ['正文']);
    await store.save(
      id: 'cv123',
      title: '更新标题',
      markdown: '# 更新',
      paragraphs: ['更新'],
      opusJson: {
        'item': {
          'modules': [
            {
              'module_content': {
                'paragraphs': [
                  {
                    'para_type': 1,
                    'extra': {
                      'nested': [1, '保留'],
                    },
                  },
                ],
              },
            },
          ],
        },
      },
      articleJson: {
        'id': 123,
        'unknown_field': {'original': true},
      },
    );
    final updated = await store.read('cv123');
    expect(updated['title'], '更新标题');
    expect(updated['version'], 2);
    expect(
      updated['opusJson']['item']['modules'][0]['module_content']['paragraphs'][0]['extra']['nested'],
      [1, '保留'],
    );
    expect(updated['articleJson']['unknown_field']['original'], true);
    final savedDir = store.directory('cv123');
    await savedDir.rename('${savedDir.path}.backup');
    expect((await store.list()).single['title'], '更新标题');
    await store.delete('cv123');
    expect(await store.list(), isEmpty);
  });

  test('preserves original data and saves original image bytes', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final requestLoop = server.forEach((request) async {
      request.response.headers.contentType = ContentType('image', 'png');
      request.response.add([1, 2, 3, 4]);
      await request.response.close();
    });
    try {
      final url = 'http://127.0.0.1:${server.port}/picture.png';
      final original = {'item': {'modules': [{'module_content': {'paragraphs': [
        {'para_type': 2, 'pic': {'pics': [{'url': url, 'width': 100, 'height': 200}]}}
      ]}}]}};
      await store.save(id: 'cv456', title: '图片', markdown: '![](<$url>)',
          paragraphs: ['正文'], opusJson: original);
      final saved = await store.read('cv456');
      expect(saved['opusJson'], original);
      final relative = (saved['images'] as Map)[url] as String;
      expect(await File('${store.directory('cv456').path}/$relative').readAsBytes(), [1, 2, 3, 4]);
      expect(saved['markdown'], contains(relative));
    } finally {
      await server.close(force: true);
      await requestLoop;
    }
  });
}
