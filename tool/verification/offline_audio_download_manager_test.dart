import 'dart:async';

import 'package:PiliPlus/pages/article/listen/settings.dart';
import 'package:PiliPlus/pages/article/offline/audio.dart';
import 'package:PiliPlus/pages/article/offline/audio_download_manager.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeDownload extends OfflineArticleAudio {
  FakeDownload(super.article);
  final started = Completer<void>();
  final gate = Completer<void>();
  bool stopped = false;
  bool disposed = false;

  @override
  Future<void> download({
    required void Function(int, int) onProgress,
    ArticleSpeechSettings? requestedSettings,
  }) async {
    onProgress(1, 3);
    started.complete();
    await gate.future;
  }

  @override
  Future<void> stop() async {
    stopped = true;
    if (!gate.isCompleted) gate.complete();
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

void main() {
  final article = <String, dynamic>{
    'id': 'cv1',
    'paragraphs': ['第一段文字', '第二段文字'],
  };
  late FakeDownload fake;
  late ArticleAudioDownloadManager manager;
  setUp(() {
    manager = ArticleAudioDownloadManager.forTesting(
      jobFactory: (value) => fake = FakeDownload(value),
      loadSettings: () async => ArticleSpeechSettings(),
    );
  });

  test(
    'prevents duplicate jobs and pause preserves completed progress',
    () async {
      final run = manager.start(article);
      await fake.started.future;
      expect(manager.activeFor('cv1'), isTrue);
      expect((manager.done, manager.total), (1, 3));
      expect(await manager.start({...article, 'id': 'cv2'}), isFalse);
      await manager.stop();
      await run;
      expect(fake.stopped, isTrue);
      expect(fake.disposed, isTrue);
      expect(manager.phase, ArticleDownloadPhase.paused);
      expect(manager.done, 1);
      expect(manager.active, isFalse);
    },
  );

  test(
    'cancel and failure have distinct states, and a new run can complete',
    () async {
      final cancelled = manager.start(article);
      await fake.started.future;
      await manager.stop(cancel: true);
      await cancelled;
      expect(manager.phase, ArticleDownloadPhase.cancelled);

      final failed = manager.start(article);
      await fake.started.future;
      fake.gate.completeError(StateError('测试错误'));
      await failed;
      expect(manager.phase, ArticleDownloadPhase.failed);
      expect(manager.error, contains('测试错误'));

      final completed = manager.start(article);
      await fake.started.future;
      fake.gate.complete();
      await completed;
      expect(manager.phase, ArticleDownloadPhase.complete);
    },
  );

  test('pause before settings finish does not start synthesis', () async {
    final settings = Completer<ArticleSpeechSettings>();
    manager = ArticleAudioDownloadManager.forTesting(
      jobFactory: (value) => fake = FakeDownload(value),
      loadSettings: () => settings.future,
    );
    final run = manager.start(article);
    await manager.stop();
    settings.complete(ArticleSpeechSettings());
    await run;
    expect(fake.started.isCompleted, isFalse);
    expect(fake.disposed, isTrue);
    expect(manager.phase, ArticleDownloadPhase.paused);
  });
}
