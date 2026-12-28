import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:PiliPlus/pages/article/offline/store.dart';
import 'package:PiliPlus/pages/article/offline/audio.dart';
import 'package:PiliPlus/pages/article/offline/audio_download_manager.dart';
import 'package:PiliPlus/pages/article/offline/wav_export.dart';
import 'package:PiliPlus/pages/article/listen/settings.dart';
import 'package:PiliPlus/pages/article/listen/view.dart';
import 'package:PiliPlus/pages/article/view.dart';
import 'package:PiliPlus/utils/storage_utils.dart';
import 'package:archive/archive.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

class OfflineArticleLibrary extends StatefulWidget {
  const OfflineArticleLibrary({super.key});

  @override
  State<OfflineArticleLibrary> createState() => _OfflineArticleLibraryState();
}

class _OfflineArticleLibraryState extends State<OfflineArticleLibrary> {
  final store = OfflineArticleStore();
  late Future<List<Map<String, dynamic>>> items = store.list();

  void refresh() => setState(() => items = store.list());

  Future<void> downloadAudio(Map<String, dynamic> article) async {
    final manager = ArticleAudioDownloadManager.instance;
    final id = article['id'] as String;
    if (manager.active) {
      SmartDialog.showToast(manager.activeFor(id) ? '此专栏正在下载音频' : '另有专栏音频正在下载');
      return;
    }
    SmartDialog.showToast('已开始下载专栏音频');
    unawaited(
      manager
          .start(
            article,
            onNotificationDenied: () {
              if (mounted) SmartDialog.showToast('通知权限未开启，可在离线缓存页查看进度和暂停下载');
            },
          )
          .then((_) {
            if (!mounted) return;
            if (manager.phase == ArticleDownloadPhase.failed) {
              SmartDialog.showToast('音频下载失败：${manager.error}');
            } else if (manager.phase == ArticleDownloadPhase.complete) {
              SmartDialog.showToast('离线音频下载完成');
            }
            refresh();
          }),
    );
  }

  Future<void> playAudio(Map<String, dynamic> article) async {
    final audio = OfflineArticleAudio(article);
    final manifest = await audio.read();
    await audio.dispose();
    if (!mounted) return;
    final files = manifest?['files'] as List?;
    if (files == null ||
        files.isEmpty ||
        files.any(
          (f) =>
              f is! String ||
              !File(path.join(audio.directory.path, f)).existsSync(),
        )) {
      await downloadAudio(article);
      return;
    }
    final provider = SpeechProvider.values
        .where((e) => e.name == manifest!['provider'])
        .firstOrNull;
    if (provider == null) {
      SmartDialog.showToast('离线音频格式不受支持');
      return;
    }
    final cover = article['cover'] as String?;
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ArticleListeningPage(
          chunks: List<String>.from(article['paragraphs'] as List),
          title: article['title'] as String? ?? '专栏听书',
          author: article['author'] as String?,
          offlineProvider: provider,
          offlineFiles: files
              .cast<String>()
              .map((f) => File(path.join(audio.directory.path, f)))
              .toList(),
          offlineCover: cover == null
              ? null
              : File(
                  path.join(
                    store.directory(article['id'] as String).path,
                    cover,
                  ),
                ),
        ),
      ),
    );
  }

  Future<void> exportAudio(Map<String, dynamic> article) async {
    final audio = OfflineArticleAudio(article);
    final manifest = await audio.read();
    final files = manifest?['files'] as List?;
    if (files == null ||
        files.isEmpty ||
        files.any(
          (f) =>
              f is! String ||
              !File(path.join(audio.directory.path, f)).existsSync(),
        )) {
      SmartDialog.showToast('音频尚未完整下载，请先下载全文语音');
      return;
    }
    if (manifest?['provider'] == SpeechProvider.microsoftDemo.name) {
      SmartDialog.showToast('微软 MP3 音频合并导出尚未支持');
      return;
    }
    SmartDialog.showLoading(msg: '正在合成长音频…');
    try {
      final bytes = await joinPcmWav(
        files
            .cast<String>()
            .map((f) => File(path.join(audio.directory.path, f)))
            .toList(),
      );
      await SmartDialog.dismiss(status: SmartStatus.loading);
      final title = (article['title'] as String? ?? '专栏').replaceAll(
        RegExp(r'[\\/:*?"<>|]'),
        '_',
      );
      await StorageUtils.saveBytes2File(name: '$title.wav', bytes: bytes);
    } catch (error) {
      SmartDialog.showToast('导出失败：$error');
    } finally {
      await SmartDialog.dismiss(status: SmartStatus.loading);
    }
  }

  Future<void> export(
    Map<String, dynamic> article, {
    required bool images,
  }) async {
    final title = (article['title'] as String? ?? '专栏').replaceAll(
      RegExp(r'[\\/:*?"<>|]'),
      '_',
    );
    if (!images) {
      await StorageUtils.saveBytes2File(
        name: '$title.md',
        bytes: Uint8List.fromList(
          utf8.encode(article['remoteMarkdown'] as String),
        ),
      );
      return;
    }
    final archive = Archive()
      ..addFile(ArchiveFile.string('$title.md', article['markdown'] as String));
    final dir = Directory(
      path.join(store.directory(article['id'] as String).path, 'images'),
    );
    if (await dir.exists()) {
      await for (final entry in dir.list(followLinks: false)) {
        if (entry is File) {
          final bytes = await entry.readAsBytes();
          archive.addFile(
            ArchiveFile(
              'images/${path.basename(entry.path)}',
              bytes.length,
              bytes,
            ),
          );
        }
      }
    }
    final bytes = ZipEncoder().encode(archive);
    await StorageUtils.saveBytes2File(
      name: '$title.zip',
      bytes: Uint8List.fromList(bytes),
    );
  }

  @override
  Widget build(
    BuildContext context,
  ) => FutureBuilder<List<Map<String, dynamic>>>(
    future: items,
    builder: (context, snapshot) {
      if (!snapshot.hasData) {
        return snapshot.hasError
            ? Center(child: Text('读取专栏失败：${snapshot.error}'))
            : const Center(child: CircularProgressIndicator());
      }
      final articles = snapshot.data!;
      if (articles.isEmpty)
        return const Center(
          child: Text(
            '暂无离线专栏\n在专栏页面的菜单中选择“保存专栏到本地”',
            textAlign: TextAlign.center,
          ),
        );
      return RefreshIndicator(
        onRefresh: () async {
          refresh();
          await items;
        },
        child: ListView.builder(
          itemCount: articles.length,
          itemBuilder: (context, index) {
            final article = articles[index];
            final id = article['id'] as String;
            final cover = article['cover'] as String?;
            final file = cover == null
                ? null
                : File(path.join(store.directory(id).path, cover));
            return ListTile(
              leading: file != null && file.existsSync()
                  ? ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Image.file(
                        file,
                        width: 80,
                        height: 45,
                        fit: BoxFit.cover,
                      ),
                    )
                  : const Icon(Icons.article_outlined),
              title: Text(
                article['title'] as String? ?? '未命名专栏',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: ListenableBuilder(
                listenable: ArticleAudioDownloadManager.instance,
                builder: (context, _) {
                  final manager = ArticleAudioDownloadManager.instance;
                  if (manager.activeFor(id)) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '音频下载中 ${manager.done}/${manager.total}${manager.notificationDenied ? ' · 通知未开启' : ''}',
                        ),
                        LinearProgressIndicator(
                          value: manager.total == 0
                              ? null
                              : manager.done / manager.total,
                        ),
                      ],
                    );
                  }
                  return FutureBuilder<Map<String, dynamic>?>(
                    future: OfflineArticleAudio(article).read(),
                    builder: (_, snapshot) {
                      final files = snapshot.data?['files'] as List?;
                      final audioDir = OfflineArticleAudio(article).directory;
                      final count =
                          files
                              ?.whereType<String>()
                              .where(
                                (name) =>
                                    File(path.join(audioDir.path, name))
                                        .existsSync(),
                              )
                              .length ??
                          0;
                      final status = files == null
                          ? '音频未下载'
                          : count == files.length
                          ? '音频已下载'
                          : '音频 $count/${files.length}';
                      return Text(
                        '${article['author'] ?? ''}  ·  正文已保存  ·  $status',
                      );
                    },
                  );
                },
              ),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => ArticlePage.offline(
                    offlineArticle: article,
                    onOfflineListen: () => playAudio(article),
                  ),
                ),
              ).then((_) => refresh()),
              trailing: PopupMenuButton<String>(
                onSelected: (action) async {
                  if (action == 'audio') {
                    await downloadAudio(article);
                  } else if (action == 'pause') {
                    await ArticleAudioDownloadManager.instance.stop();
                    if (mounted) refresh();
                  } else if (action == 'cancel') {
                    await ArticleAudioDownloadManager.instance.stop(
                      cancel: true,
                    );
                    if (mounted) refresh();
                  } else if (action == 'play') {
                    await playAudio(article);
                  } else if (action == 'exportAudio') {
                    await exportAudio(article);
                  } else if (action == 'md' || action == 'zip') {
                    await export(article, images: action == 'zip');
                  } else if (action == 'delete') {
                    if (ArticleAudioDownloadManager.instance.activeFor(id)) {
                      SmartDialog.showToast('请先暂停或取消音频下载');
                      return;
                    }
                    final accepted = await showDialog<bool>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: const Text('删除离线专栏？'),
                        content: const Text('将删除本地保存的正文、图片和离线音频。'),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(context, false),
                            child: const Text('取消'),
                          ),
                          TextButton(
                            onPressed: () => Navigator.pop(context, true),
                            child: const Text('删除'),
                          ),
                        ],
                      ),
                    );
                    if (accepted == true) {
                      await store.delete(id);
                      final audio = OfflineArticleAudio(article);
                      if (await audio.directory.exists())
                        await audio.directory.delete(recursive: true);
                      await audio.dispose();
                      if (mounted) refresh();
                    }
                  }
                },
                itemBuilder: (_) => [
                  if (ArticleAudioDownloadManager.instance.activeFor(id)) ...[
                    const PopupMenuItem(value: 'pause', child: Text('暂停音频下载')),
                    const PopupMenuItem(value: 'cancel', child: Text('取消音频下载')),
                  ] else
                    const PopupMenuItem(
                      value: 'audio',
                      child: Text('下载或继续下载音频'),
                    ),
                  const PopupMenuItem(value: 'play', child: Text('离线听书')),
                  const PopupMenuItem(
                    value: 'exportAudio',
                    child: Text('导出长音频（WAV）'),
                  ),
                  const PopupMenuItem(
                    value: 'md',
                    child: Text('导出 Markdown（网络图片）'),
                  ),
                  const PopupMenuItem(
                    value: 'zip',
                    child: Text('导出 Markdown 与图片（ZIP）'),
                  ),
                  const PopupMenuItem(value: 'delete', child: Text('删除')),
                ],
              ),
            );
          },
        ),
      );
    },
  );
}
