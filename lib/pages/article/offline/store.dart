import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/utils/path_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:html/parser.dart' as html;
import 'package:path/path.dart' as path;

/// Explicitly saved articles are separate from the evictable speech cache.
class OfflineArticleStore {
  OfflineArticleStore({Directory? root})
    : root =
          root ?? Directory(path.join(appSupportDirPath, 'offline_articles'));

  final Directory root;
  static String key(String id) => sha256.convert(utf8.encode(id)).toString();
  Directory directory(String id) => Directory(path.join(root.path, key(id)));

  Future<List<Map<String, dynamic>>> list() async {
    if (!await root.exists()) return [];
    final result = <Map<String, dynamic>>[];
    await for (final entry in root.list(followLinks: false)) {
      final name = path.basename(entry.path);
      if (entry is Directory &&
          RegExp(r'^[a-f0-9]{64}\.backup$').hasMatch(name)) {
        final original = Directory(
          entry.path.substring(0, entry.path.length - '.backup'.length),
        );
        if (!await original.exists()) await entry.rename(original.path);
      }
    }
    await for (final entry in root.list(followLinks: false)) {
      if (entry is! Directory ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(path.basename(entry.path)))
        continue;
      try {
        final json = jsonDecode(
          await File(path.join(entry.path, 'article.json')).readAsString(),
        );
        if (json is Map<String, dynamic>) result.add(json);
      } on Object {
        /* Ignore incomplete or damaged entries. */
      }
    }
    result.sort(
      (a, b) => (b['savedAt'] as String? ?? '').compareTo(
        a['savedAt'] as String? ?? '',
      ),
    );
    return result;
  }

  Future<Map<String, dynamic>> read(String id) async =>
      Map<String, dynamic>.from(
        jsonDecode(
          await File(path.join(directory(id).path, 'article.json'))
              .readAsString(),
        ) as Map,
      );

  /// Writes a new snapshot in a separate directory and restores the old one if
  /// replacement fails. A failed image download leaves the old snapshot intact.
  Future<void> save({
    required String id,
    required String title,
    required String markdown,
    required List<String> paragraphs,
    String? author,
    String? cover,
    String? url,
    Map<String, dynamic>? opusJson,
    Map<String, dynamic>? articleJson,
  }) async {
    await root.create(recursive: true);
    final destination = directory(id);
    final temporary = await root.createTemp('article-save-');
    final backup = Directory('${destination.path}.backup');
    try {
      final images = Directory(path.join(temporary.path, 'images'));
      await images.create();
      final sources = <String>{};
      final pattern = RegExp(r'!\[[^\]]*\]\(<([^>]+)>\)');
      for (final match in pattern.allMatches(markdown)) {
        sources.add(match[1]!);
      }
      void collect(dynamic value) {
        if (value is Map) {
          for (final child in value.values) {
            collect(child);
          }
        } else if (value is List) {
          for (final child in value) {
            collect(child);
          }
        } else if (value is String) {
          final candidate = value.startsWith('//') ? 'https:$value' : value;
          final uri = Uri.tryParse(candidate);
          if (uri != null &&
              {'http', 'https'}.contains(uri.scheme) &&
              (uri.host.endsWith('.hdslb.com') ||
                  RegExp(
                    r'\.(png|jpe?g|webp|gif|bmp)(?:@[^/]*)?$',
                    caseSensitive: false,
                  ).hasMatch(uri.path))) {
            sources.add(value);
          }
        }
      }

      collect(opusJson);
      collect(articleJson);
      final htmlContent = articleJson?['content'];
      if (htmlContent is String) {
        for (final image in html.parse(htmlContent).querySelectorAll('img')) {
          final src = image.attributes['src'] ?? image.attributes['data-src'];
          if (src != null && src.isNotEmpty) sources.add(src);
        }
      }
      if (cover != null && cover.isNotEmpty) sources.add(cover);
      final links = <String, String>{};
      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(seconds: 45),
          headers: {'Referer': 'https://www.bilibili.com/'},
        ),
      );
      try {
        for (final original in sources) {
          final normalized = original.startsWith('//')
              ? 'https:$original'
              : original;
          final uri = Uri.tryParse(normalized);
          if (uri == null || !{'http', 'https'}.contains(uri.scheme)) {
            throw StateError('无法离线保存图片地址：$original');
          }
          final ext = path.extension(uri.path).toLowerCase();
          final safeExt =
              RegExp(r'^\.(jpg|jpeg|png|webp|gif|bmp)$').hasMatch(ext)
              ? ext
              : '.img';
          final name = '${sha256.convert(utf8.encode(original))}$safeExt';
          await dio.download(normalized, path.join(images.path, name));
          links[original] = 'images/$name';
          links.putIfAbsent(original.split('@').first, () => 'images/$name');
        }
      } finally {
        dio.close(force: true);
      }
      var localMarkdown = markdown;
      for (final entry in links.entries) {
        localMarkdown = localMarkdown.replaceAll(
          '(<${entry.key}>)',
          '(<${entry.value}>)',
        );
      }
      final data = <String, Object?>{
        'version': opusJson != null || articleJson != null ? 2 : 1,
        'id': id,
        'title': title,
        'author': author,
        'url': url,
        'cover': cover == null ? null : links[cover],
        'markdown': localMarkdown,
        'remoteMarkdown': markdown,
        'paragraphs': paragraphs,
        if (opusJson != null) 'opusJson': opusJson,
        if (articleJson != null) 'articleJson': articleJson,
        'images': links,
        'savedAt': DateTime.now().toUtc().toIso8601String(),
      };
      await File(path.join(temporary.path, 'article.json'))
          .writeAsString(jsonEncode(data), flush: true);
      if (await backup.exists()) {
        if (await destination.exists()) {
          await backup.delete(recursive: true);
        } else {
          await backup.rename(destination.path);
        }
      }
      if (await destination.exists()) await destination.rename(backup.path);
      try {
        await temporary.rename(destination.path);
      } on Object {
        if (await backup.exists()) await backup.rename(destination.path);
        rethrow;
      }
      if (await backup.exists()) await backup.delete(recursive: true);
    } finally {
      if (await temporary.exists()) await temporary.delete(recursive: true);
    }
  }

  Future<void> delete(String id) async {
    final dir = directory(id);
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}
