import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/pages/article/listen/settings.dart';
import 'package:PiliPlus/pages/article/listen/speech_cache.dart';
import 'package:PiliPlus/pages/article/listen/speech_text.dart';
import 'package:PiliPlus/pages/article/listen/synthesizer.dart';
import 'package:PiliPlus/pages/article/offline/store.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

/// Long-lived, explicitly downloaded speech, not managed by the LRU cache.
class OfflineArticleAudio {
  OfflineArticleAudio(this.article, {OfflineArticleStore? store})
    : store = store ?? OfflineArticleStore();
  final Map<String, dynamic> article;
  final OfflineArticleStore store;
  ArticleSynthesizer? _synthesizer;
  ArticleSynthesizer get synthesizer => _synthesizer ??= ArticleSynthesizer();
  bool cancelled = false;
  Directory get directory => Directory(
    path.join(
      store.root.path,
      'audio-${OfflineArticleStore.key(article['id'] as String)}',
    ),
  );
  File get manifest => File(path.join(directory.path, 'manifest.json'));

  Future<Map<String, dynamic>?> read() async {
    try {
      final data = Map<String, dynamic>.from(
        jsonDecode(await manifest.readAsString()) as Map,
      );
      final paragraphs = List<String>.from(article['paragraphs'] as List);
      if (data['textHash'] !=
          sha256.convert(utf8.encode(jsonEncode(paragraphs))).toString())
        return null;
      return data;
    } on Object {
      return null;
    }
  }

  Future<void> stop() async {
    cancelled = true;
    await _synthesizer?.cancel();
  }

  Future<void> dispose() async => _synthesizer?.dispose();

  Future<void> download({
    required void Function(int done, int total) onProgress,
    ArticleSpeechSettings? requestedSettings,
  }) async {
    final settings = requestedSettings ?? await ArticleSpeechSettings.load();
    final paragraphs = List<String>.from(article['paragraphs'] as List);
    if (paragraphs.isEmpty) throw StateError('专栏没有可朗读的正文');
    final plan = settings.provider == SpeechProvider.microsoftDemo
        ? microsoftSpeechPlaybackPlan(paragraphs)
        : articleSpeechPlaybackPlan(paragraphs);
    String? engine;
    String? voice;
    if (settings.provider == SpeechProvider.system) {
      if (!Platform.isAndroid) throw StateError('当前平台暂不支持下载系统语音');
      engine = settings.systemEngine.isNotEmpty
          ? settings.systemEngine
          : await synthesizer.system.getDefaultEngine.timeout(
              const Duration(seconds: 5),
            ) as String?;
      if (engine == null || engine.isEmpty) throw StateError('无法确定系统 TTS 引擎');
      await synthesizer.useSystemEngine(engine);
      voice = settings.systemVoice;
      if (voice.isEmpty) {
        final resolved = await synthesizer.system.getDefaultVoice.timeout(
          const Duration(seconds: 5),
        );
        if (resolved is Map &&
            resolved['name'] is String &&
            (resolved['locale'] as String? ?? '')
                    .replaceAll('_', '-')
                    .toLowerCase() ==
                settings.systemLocale.replaceAll('_', '-').toLowerCase()) {
          voice = resolved['name'] as String;
        }
      }
      if (voice.isEmpty) throw StateError('无法确定系统 TTS 音色，请在语音设置中手动选择');
    }
    if (cancelled) return;
    final keys = plan.chunks
        .map(
          (text) => ArticleSpeechCache.keyFor(
            text,
            settings,
            systemEngine: engine,
            systemVoice: voice,
          ),
        )
        .toList();
    final identity = sha256.convert(utf8.encode(jsonEncode(keys))).toString();
    final old = await read();
    await directory.create(recursive: true);
    // Keep prior completed files until the new manifest is ready, and store
    // each audio version under a unique name to avoid corrupting an old one.
    final data = <String, Object?>{
      'version': 1,
      'identity': identity,
      'textHash': sha256
          .convert(utf8.encode(jsonEncode(paragraphs)))
          .toString(),
      'provider': settings.provider.name,
      'chunks': plan.chunks,
      'paragraphIndexes': plan.paragraphIndexes,
      'files': <String?>[],
    };
    final files = data['files']! as List<String?>;
    final previousFiles = old?['identity'] == identity
        ? (old?['files'] as List? ?? [])
        : [];
    final extension = settings.provider == SpeechProvider.microsoftDemo
        ? 'mp3'
        : 'wav';
    for (var i = 0; i < plan.chunks.length; i++) {
      final name = i < previousFiles.length
          ? previousFiles[i] as String?
          : null;
      files.add(
        name != null && await File(path.join(directory.path, name)).exists()
            ? name
            : null,
      );
    }
    Future<void> checkpoint() async {
      final part = File('${manifest.path}.part');
      await part.writeAsString(jsonEncode(data), flush: true);
      await part.rename(manifest.path);
    }

    await checkpoint();
    final cache = ArticleSpeechCache();
    onProgress(files.whereType<String>().length, files.length);
    for (var i = 0; i < plan.chunks.length; i++) {
      if (cancelled) return;
      if (files[i] != null) continue;
      final name = '$identity-$i.$extension';
      final file = File(path.join(directory.path, name));
      final temp = File(
        path.join(directory.path, '$identity-$i.part.$extension'),
      );
      try {
        final restored = await cache.restore(keys[i], extension, temp.path);
        if (restored == null) {
          await synthesizer.synthesize(
            plan.chunks[i],
            settings,
            temp.path,
            resolvedSystemEngine: engine,
            resolvedSystemVoice: voice,
          );
          if (!cancelled) await cache.store(keys[i], extension, temp);
        }
        if (cancelled) return;
        if (await temp.length() == 0) throw StateError('生成的音频为空');
        if (await file.exists()) await file.delete();
        await temp.rename(file.path);
        files[i] = name;
        await checkpoint();
        onProgress(files.whereType<String>().length, files.length);
      } finally {
        if (await temp.exists()) await temp.delete();
      }
    }
  }
}
