import 'dart:io';

import 'package:PiliPlus/pages/article/offline/image_scope.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('resolves only files within the saved image directory', () {
    final scope = OfflineImageScope(
      directory: Directory('/saved/article'),
      images: const {
        'https://image.test/a.png': 'images/a.png',
        'https://image.test/escape.png': '../escape.png',
      },
      child: const SizedBox(),
    );
    expect(scope.fileFor('https://image.test/a.png')?.path.replaceAll('\\', '/'), endsWith('/saved/article/images/a.png'));
    expect(scope.fileFor('https://image.test/a.png@100w')?.path.replaceAll('\\', '/'), endsWith('/saved/article/images/a.png'));
    expect(scope.fileFor('https://image.test/escape.png'), isNull);
    expect(scope.fileFor('https://image.test/missing.png'), isNull);
  });
}
