import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/common/widgets/scaffold/simple_scaffold.dart';
import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:PiliPlus/pages/article/listen/settings.dart';
import 'package:PiliPlus/pages/article/listen/settings_view.dart';
import 'package:PiliPlus/pages/article/listen/synthesizer.dart';
import 'package:PiliPlus/pages/article/offline/store.dart';
import 'package:PiliPlus/pages/article/offline/image_scope.dart';
import 'package:PiliPlus/pages/article/view.dart';
import 'package:PiliPlus/models/common/image_preview_type.dart';
import 'package:PiliPlus/models/dynamics/result.dart';
import 'package:PiliPlus/models_new/article/article_view/data.dart';
import 'package:PiliPlus/pages/article/widgets/opus_content.dart';
import 'package:PiliPlus/pages/article/widgets/article_ops.dart';
import 'package:PiliPlus/pages/article/widgets/html_render.dart';
import 'package:PiliPlus/common/widgets/sliver/sliver_reverse.dart';
import 'package:PiliPlus/pages/article/widgets/reading_settings.dart';
import 'package:PiliPlus/utils/font_utils.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/date_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:html/parser.dart' as html;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

/// The offline data source for ArticlePage. Old snapshots contain Markdown,
/// so their body uses a Markdown renderer with the reader's typography.
class OfflineArticlePageState extends State<ArticlePage> {
  int _coverIndex = 0;
  late ArticleReadingSettings settings = ArticleReadingSettings.load();
  StreamSubscription<dynamic>? subscription;
  Map<String, dynamic> get article => widget.offlineArticle!;

  @override
  void initState() {
    super.initState();
    _loadFont();
    subscription = GStorage.setting
        .watch(key: SettingBoxKey.articleReadingSettings)
        .listen((_) {
          if (!mounted) return;
          setState(() => settings = ArticleReadingSettings.load());
          _loadFont();
        });
  }

  Future<void> _loadFont() async {
    if (settings.fontFamily case final family?) {
      await FontUtils.loadFontIfNecessary(family);
      if (mounted) setState(() {});
    }
  }

  @override
  void dispose() {
    subscription?.cancel();
    super.dispose();
  }

  Future<void> _speechSettings() async {
    final synthesizer = ArticleSynthesizer();
    SmartDialog.showLoading(msg: '正在打开语音设置…');
    try {
      final speech = await ArticleSpeechSettings.load();
      await SmartDialog.dismiss(status: SmartStatus.loading);
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => ArticleSpeechSettingsPage(
            settings: speech,
            synthesizer: synthesizer,
            onSave: (value) => value.save(),
          ),
        ),
      );
    } catch (_) {
      SmartDialog.showToast('语音设置加载失败，请重试');
    } finally {
      await SmartDialog.dismiss(status: SmartStatus.loading);
      await synthesizer.dispose();
    }
  }

  Future<void> _readingSettings(ThemeData theme) async {
    setState(() => settings = ArticleReadingSettings.load());
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: theme.colorScheme.surface,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .9,
      ),
      builder: (_) => ArticleReadingSettingsPanel(
        settings: settings,
        onSpeechSettings: _speechSettings,
        onChanged: (value) {
          setState(() => settings = value);
          value.save().catchError(
            (Object _) => SmartDialog.showToast('阅读设置保存失败，请重试'),
          );
        },
      ),
    );
  }

  String get _body {
    final blocks = (article['markdown'] as String? ?? '').split('\n\n');
    if (blocks.isNotEmpty && blocks.first.startsWith('# ')) blocks.removeAt(0);
    if (article['author'] != null &&
        blocks.isNotEmpty &&
        blocks.first.startsWith('作者：'))
      blocks.removeAt(0);
    if (article['url'] != null &&
        blocks.isNotEmpty &&
        blocks.first.startsWith('原文：'))
      blocks.removeAt(0);
    return blocks.join('\n\n');
  }

  Widget? _nativeContent(BuildContext context, double width, ThemeData theme) {
    final opusJson = article['opusJson'];
    final articleJson = article['articleJson'];
    if (opusJson is! Map && articleJson is! Map) return null;
    final opus = opusJson is Map
        ? DynamicItemModel.fromOpusJson(Map<String, dynamic>.from(opusJson))
        : null;
    final data = articleJson is Map
        ? ArticleViewData.fromJson(Map<String, dynamic>.from(articleJson))
        : null;
    final paragraphs = opus?.modules.moduleContent ?? data?.opus?.content;
    if (paragraphs != null) {
      return OpusContent(
        opus: paragraphs,
        images: () => paragraphs
            .where((e) => e.paraType == 2 && e.pic?.pics?.isNotEmpty == true)
            .map((e) => SourceModel(url: e.pic!.pics!.first.url!))
            .toList(),
        maxWidth: width,
        opusId: opus?.idStr?.toString() ?? article['id'].toString(),
        reverse: false,
        readingSettings: settings,
      );
    }
    if (data?.type == 3 && data?.ops != null) {
      return ArticleOpus(
        reverse: false,
        ops: data!.ops,
        maxWidth: width,
        readingSettings: settings,
      );
    }
    if (data?.content case final content?) {
      final children = html.parse(content).body?.children ?? [];
      if (children.isEmpty) {
        return SliverToBoxAdapter(
          child: htmlRender(
            context: context,
            html: content,
            maxWidth: width,
            readingSettings: settings,
            readingBackground: theme.colorScheme.surface,
          ),
        );
      }
      return SliverListReverse.separated(
        reverse: false,
        itemCount: children.length,
        itemBuilder: (context, index) => htmlRender(
          context: context,
          element: children[index],
          maxWidth: width,
          readingSettings: settings,
          readingBackground: theme.colorScheme.surface,
        ),
        separatorBuilder: (_, _) => SizedBox(height: settings.paragraphSpacing),
      );
    }
    return const SliverToBoxAdapter(child: Text('无法读取已保存的专栏正文'));
  }

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    final theme = settings.readerTheme(base);
    final dir = OfflineArticleStore().directory(article['id'] as String);
    final cover = article['cover'] as String?;
    final rawOpus = article['opusJson'];
    final savedOpus = rawOpus is Map
        ? DynamicItemModel.fromOpusJson(Map<String, dynamic>.from(rawOpus))
        : null;
    final collection = savedOpus?.modules.moduleCollection;
    final headerPics = savedOpus?.modules.moduleTop?.display?.album?.pics;
    final rawArticle = article['articleJson'];
    final savedArticle = rawArticle is Map
        ? ArticleViewData.fromJson(Map<String, dynamic>.from(rawArticle))
        : null;
    final publishedAt =
        savedOpus?.modules.moduleAuthor?.pubTs ?? savedArticle?.publishTime;
    final images = article['images'] is Map
        ? Map<String, String>.from(article['images'] as Map)
        : <String, String>{};
    final textStyle = settings.textStyle.copyWith(
      color: theme.colorScheme.onSurface,
    );
    final heading = textStyle.copyWith(fontWeight: FontWeight.bold);
    final overlay =
        theme.appBarTheme.systemOverlayStyle ??
        (base.brightness == Brightness.dark
                ? SystemUiOverlayStyle.light
                : SystemUiOverlayStyle.dark)
            .copyWith(
              statusBarColor: Colors.transparent,
              systemNavigationBarColor: Colors.transparent,
            );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlay,
      child: OfflineImageScope(
        directory: dir,
        images: images,
        child: Theme(
          data: theme,
          child: SimpleScaffold(
            backgroundColor: settings.backgroundFor(base.brightness),
            appBar: AppBar(
              title: Text(
                article['title'] as String? ?? '离线专栏',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              actions: [
                if (widget.onOfflineListen != null)
                  IconButton(
                    tooltip: '离线听书',
                    icon: const Icon(Icons.headphones_outlined),
                    onPressed: widget.onOfflineListen,
                  ),
                IconButton(
                  tooltip: '阅读设置',
                  icon: const Icon(Icons.text_fields),
                  onPressed: () => _readingSettings(theme),
                ),
                const SizedBox(width: 6),
              ],
            ),
            body: SelectionArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final native = _nativeContent(
                    context,
                    (constraints.maxWidth - 2 * settings.pageMargin).clamp(
                      1,
                      double.infinity,
                    ),
                    theme,
                  );
                  return CustomScrollView(
                    slivers: [
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          settings.pageMargin,
                          8,
                          settings.pageMargin,
                          32 + MediaQuery.viewPaddingOf(context).bottom,
                        ),
                        sliver: SliverMainAxisGroup(
                          slivers: [
                            SliverToBoxAdapter(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (headerPics != null &&
                                      headerPics.isNotEmpty) ...[
                                    Builder(
                                      builder: (context) {
                                        final availableWidth =
                                            (constraints.maxWidth -
                                                    2 * settings.pageMargin)
                                                .clamp(1.0, double.infinity);
                                        final height = availableWidth * 9 / 16;
                                        final scope = OfflineImageScope.maybeOf(
                                          context,
                                        )!;
                                        return Stack(
                                          children: [
                                            SizedBox(
                                              height: height,
                                              child: PageView.builder(
                                                itemCount: headerPics.length,
                                                onPageChanged: (value) =>
                                                    setState(
                                                      () => _coverIndex = value,
                                                    ),
                                                itemBuilder: (_, index) =>
                                                    GestureDetector(
                                                      onTap: () {
                                                        final files = headerPics
                                                            .map(
                                                              (pic) =>
                                                                  scope.fileFor(
                                                                    pic.url,
                                                                  ),
                                                            )
                                                            .toList();
                                                        if (files.any(
                                                          (file) =>
                                                              file == null,
                                                        ))
                                                          return;
                                                        PageUtils.imageView(
                                                          initialPage: index,
                                                          imgList: files
                                                              .map(
                                                                (
                                                                  file,
                                                                ) => SourceModel(
                                                                  sourceType:
                                                                      SourceType
                                                                          .fileImage,
                                                                  url: file!
                                                                      .path,
                                                                ),
                                                              )
                                                              .toList(),
                                                        );
                                                      },
                                                      child: scope.image(
                                                        headerPics[index].url,
                                                        width: availableWidth,
                                                        height: height,
                                                        fit: BoxFit.cover,
                                                      ),
                                                    ),
                                              ),
                                            ),
                                            Positioned(
                                              top: 12,
                                              right: 12,
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 6,
                                                      vertical: 2,
                                                    ),
                                                decoration: BoxDecoration(
                                                  color: Colors.black54,
                                                  borderRadius:
                                                      BorderRadius.circular(5),
                                                ),
                                                child: Text(
                                                  '${_coverIndex + 1}/${headerPics.length}',
                                                  style: const TextStyle(
                                                    color: Colors.white,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                        );
                                      },
                                    ),
                                    SizedBox(height: settings.paragraphSpacing),
                                  ] else if (cover != null &&
                                      cover.startsWith('images/') &&
                                      !cover.contains('..')) ...[
                                    AspectRatio(
                                      aspectRatio: 16 / 9,
                                      child: Image.file(
                                        File(path.join(dir.path, cover)),
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, _, _) =>
                                            const SizedBox.shrink(),
                                      ),
                                    ),
                                    SizedBox(height: settings.paragraphSpacing),
                                  ],
                                  Text(
                                    article['title'] as String? ?? '未命名专栏',
                                    style: heading.copyWith(
                                      fontSize: settings.fontSize * 17 / 16,
                                    ),
                                  ),
                                  if (article['author'] case final String author
                                      when author.isNotEmpty) ...[
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 10,
                                      ),
                                      child: Row(
                                        children: [
                                          if (savedOpus
                                                      ?.modules
                                                      .moduleAuthor
                                                      ?.face !=
                                                  null ||
                                              savedArticle?.author?.face !=
                                                  null) ...[
                                            NetworkImgLayer(
                                              src:
                                                  savedOpus
                                                      ?.modules
                                                      .moduleAuthor
                                                      ?.face ??
                                                  savedArticle?.author?.face,
                                              width: 40,
                                              height: 40,
                                              type: .avatar,
                                            ),
                                            const SizedBox(width: 10),
                                          ],
                                          Flexible(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(author, style: textStyle),
                                                if (publishedAt != null)
                                                  Text(
                                                    DateFormatUtils.format(
                                                      publishedAt,
                                                    ),
                                                    style: theme
                                                        .textTheme
                                                        .labelSmall
                                                        ?.copyWith(
                                                          color: theme
                                                              .colorScheme
                                                              .outline,
                                                        ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                  if (collection != null) ...[
                                    SizedBox(height: settings.paragraphSpacing),
                                    opusCollection(
                                      theme.colorScheme,
                                      collection,
                                    ),
                                  ],
                                  SizedBox(height: settings.paragraphSpacing),
                                  if (native == null)
                                    const Padding(
                                      padding: EdgeInsets.only(bottom: 12),
                                      child: Text('此缓存来自旧版本；联网重新保存后可还原原文结构。'),
                                    ),
                                  if (native == null)
                                    MarkdownBody(
                                      data: _body,
                                      styleSheet: MarkdownStyleSheet(
                                        p: textStyle,
                                        h1: heading.copyWith(
                                          fontSize: settings.fontSize * 1.35,
                                        ),
                                        h2: heading.copyWith(
                                          fontSize: settings.fontSize * 1.2,
                                        ),
                                        h3: heading,
                                        h4: heading,
                                        h5: heading,
                                        h6: heading,
                                        blockquote: textStyle,
                                        listBullet: textStyle,
                                        blockSpacing: settings.paragraphSpacing,
                                      ),
                                      imageBuilder: (uri, title, alt) {
                                        if (uri.scheme.isNotEmpty ||
                                            !uri.path.startsWith('images/') ||
                                            uri.path.contains('..')) {
                                          return const Text('[图片不可用]');
                                        }
                                        return Image.file(
                                          File(path.join(dir.path, uri.path)),
                                          errorBuilder: (_, _, _) =>
                                              const Text('[图片不可用]'),
                                        );
                                      },
                                    ),
                                ],
                              ),
                            ),
                            if (native != null) native,
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
