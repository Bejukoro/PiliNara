import 'package:PiliPlus/models/dynamics/article_content_model.dart' as model;
import 'package:PiliPlus/models_new/article/article_view/ops.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

String _escape(String text) => text.replaceAllMapped(
  RegExp(r'[\\`*\[\]<>]'),
  (m) => '\\${m[0]}',
);

/// Converts supported article blocks to portable Markdown.
String articleMarkdown({
  required String title,
  String? author,
  String? url,
  List<model.ArticleContentModel>? opus,
  List<ArticleOps>? ops,
  String? content,
}) {
  String inline(Iterable<model.Node>? nodes) =>
      (nodes ?? const <model.Node>[]).map((node) {
        var text = _escape(
          node.word?.words ??
              node.rich?.text ??
              node.rich?.origText ??
              node.formula?.latexContent ??
              '',
        );
        final style = node.word?.style ?? node.rich?.style;
        if (style?.bold == true) text = '**$text**';
        if (style?.italic == true) text = '*$text*';
        if (style?.strikethrough == true) text = '~~$text~~';
        final link = node.rich?.jumpUrl;
        if (link != null && link.isNotEmpty) text = '[$text](<$link>)';
        return text;
      }).join();

  Iterable<String> blocks(model.ArticleContentModel item) sync* {
    if (item.heading != null) yield '## ${inline(item.heading?.nodes)}';
    if (item.text != null) yield inline(item.text?.nodes);
    for (final pic in item.pic?.pics ?? <model.Pic>[]) {
      if (pic.url?.isNotEmpty == true) yield '![](<${pic.url}>)';
    }
    if (item.pic?.url?.isNotEmpty == true) yield '![](<${item.pic!.url}>)';
    if (item.code?.content case final code?) {
      final maxTicks = RegExp(r'`+')
          .allMatches(code)
          .fold<int>(
            2,
            (n, m) => n > m[0]!.length ? n : m[0]!.length,
          );
      final fence = '`' * (maxTicks + 1);
      yield '$fence${item.code?.lang ?? ''}\n$code\n$fence';
    }
    for (final child
        in item.blockquote?.children ?? <model.ArticleContentModel>[]) {
      for (final block in blocks(child)) {
        yield block.split('\n').map((line) => '> $line').join('\n');
      }
    }
    for (final entry in item.list?.items ?? <model.Item>[]) {
      yield '${'  ' * ((entry.level ?? 1) - 1).clamp(0, 8)}- ${inline(entry.nodes)}';
    }
    for (final child in item.list?.children ?? <model.Child>[]) {
      for (final nested in child.children ?? <model.ArticleContentModel>[]) {
        yield* blocks(nested);
      }
    }
    if (item.linkCard?.card case final card?) {
      final name =
          card.ugc?.title ?? card.opus?.title ?? card.common?.title ?? '卡片';
      final link =
          card.ugc?.jumpUrl ?? card.opus?.jumpUrl ?? card.common?.jumpUrl;
      yield link == null ? '[${_escape(name)}]' : '[${_escape(name)}](<$link>)';
    }
  }

  String htmlNode(dom.Node node) {
    if (node is dom.Text) return _escape(node.text);
    if (node is! dom.Element) return node.nodes.map(htmlNode).join();
    final inner = node.nodes.map(htmlNode).join();
    final tag = node.localName;
    switch (tag) {
      case 'script':
      case 'style':
      case 'iframe':
        return '';
      case 'br':
        return '  \n';
      case 'strong':
      case 'b':
        return '**$inner**';
      case 'em':
      case 'i':
        return '*$inner*';
      case 'del':
      case 's':
        return '~~$inner~~';
      case 'a':
        final href = node.attributes['href'];
        return href == null ? inner : '[$inner](<$href>)';
      case 'img':
        final src = node.attributes['data-src'] ?? node.attributes['src'];
        return src == null
            ? ''
            : '![${_escape(node.attributes['alt'] ?? '')}](<$src>)';
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
        return '\n\n${'#' * int.parse(tag![1])} $inner\n\n';
      case 'p':
      case 'div':
        return '\n\n$inner\n\n';
      case 'li':
        return '\n- $inner';
      case 'blockquote':
        return '\n\n${inner.trim().split('\n').map((s) => '> $s').join('\n')}\n\n';
      case 'pre':
        return '\n\n```\n${node.text}\n```\n\n';
      case 'code':
        return '`$inner`';
      default:
        return inner;
    }
  }

  final body = <String>[];
  if (opus != null && opus.isNotEmpty) {
    for (final item in opus) {
      body.addAll(blocks(item));
    }
  } else if (ops != null && ops.isNotEmpty) {
    for (final item in ops) {
      if (item.insert case final String text) {
        body.add(_escape(text));
      } else if (item.insert case Insert(:final card?)) {
        if (card.url?.isNotEmpty == true)
          body.add('![${_escape(card.alt?.toString() ?? '')}](<${card.url}>)');
      }
    }
  } else if (content != null) {
    body.add(htmlNode(html.parse(content).body!));
  }
  return [
    '# ${_escape(title)}',
    if (author?.isNotEmpty == true) '作者：${_escape(author!)}',
    if (url?.isNotEmpty == true) '原文：<$url>',
    ...body.where((s) => s.trim().isNotEmpty),
  ].join('\n\n').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
}
