import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as path;

/// Resolves the original image URLs against an offline article snapshot.
class OfflineImageScope extends InheritedWidget {
  const OfflineImageScope({
    super.key,
    required this.directory,
    required this.images,
    required super.child,
  });
  final Directory directory;
  final Map<String, String> images;

  static OfflineImageScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<OfflineImageScope>();

  File? fileFor(String? url) {
    if (url == null) return null;
    final relative = images[url] ?? images[url.split('@').first];
    if (relative == null ||
        !relative.startsWith('images/') ||
        relative.contains('..'))
      return null;
    return File(path.join(directory.path, relative));
  }

  Widget image(String? url, {double? width, double? height, BoxFit? fit}) {
    final file = fileFor(url);
    if (file == null) return SizedBox(width: width, height: height);
    return Image.file(
      file,
      width: width,
      height: height,
      fit: fit,
      errorBuilder: (_, _, _) => SizedBox(width: width, height: height),
    );
  }

  @override
  bool updateShouldNotify(OfflineImageScope oldWidget) =>
      directory.path != oldWidget.directory.path || images != oldWidget.images;
}
