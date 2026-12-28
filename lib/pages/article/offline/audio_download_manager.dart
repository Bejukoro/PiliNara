import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/pages/article/listen/settings.dart';
import 'package:PiliPlus/pages/article/listen/speech_text.dart';
import 'package:PiliPlus/pages/article/offline/audio.dart';
import 'package:PiliPlus/utils/permission_handler.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum ArticleDownloadPhase {
  idle,
  starting,
  downloading,
  stopping,
  paused,
  cancelled,
  complete,
  failed,
}

class ArticleAudioDownloadManager extends ChangeNotifier {
  ArticleAudioDownloadManager._({
    OfflineArticleAudio Function(Map<String, dynamic>)? jobFactory,
    Future<ArticleSpeechSettings> Function()? loadSettings,
  }) : _jobFactory = jobFactory ?? OfflineArticleAudio.new,
       _loadSettings = loadSettings ?? ArticleSpeechSettings.load {
    if (Platform.isAndroid) _channel.setMethodCallHandler(_handleNative);
  }
  @visibleForTesting
  ArticleAudioDownloadManager.forTesting({
    required OfflineArticleAudio Function(Map<String, dynamic>) jobFactory,
    required Future<ArticleSpeechSettings> Function() loadSettings,
  }) : this._(jobFactory: jobFactory, loadSettings: loadSettings);
  static final instance = ArticleAudioDownloadManager._();
  static const _channel = MethodChannel('PiliNara/offline_audio');
  final OfflineArticleAudio Function(Map<String, dynamic>) _jobFactory;
  final Future<ArticleSpeechSettings> Function() _loadSettings;

  ArticleDownloadPhase phase = ArticleDownloadPhase.idle;
  String? articleId;
  String? error;
  int done = 0;
  int total = 0;
  bool notificationDenied = false;
  OfflineArticleAudio? _job;
  String? _stopReason;
  bool get active => _job != null;
  bool activeFor(String id) => active && articleId == id;

  Future<void> _handleNative(MethodCall call) async {
    if (call.method == 'action') {
      await stop(cancel: call.arguments == 'cancel');
    } else if (call.method == 'serviceError') {
      error = '后台服务启动失败：${call.arguments}';
      await stop();
    }
  }

  Future<bool> start(
    Map<String, dynamic> article, {
    void Function()? onNotificationDenied,
  }) async {
    final id = article['id'] as String;
    if (active) return false;
    phase = ArticleDownloadPhase.starting;
    articleId = id;
    error = null;
    done = 0;
    total = 0;
    notificationDenied = false;
    _stopReason = null;
    final job = _job = _jobFactory(article);
    notifyListeners();
    var serviceStarted = false;
    Timer? heartbeat;
    try {
      if (Platform.isAndroid) {
        final permission = await Permission.notification.request();
        notificationDenied = !permission.isGranted;
        if (notificationDenied) onNotificationDenied?.call();
        if (_stopReason != null) return true;
        await _channel
            .invokeMethod<void>('start', {
              'title': article['title'] ?? '专栏音频',
              'total': 0,
            })
            .timeout(const Duration(seconds: 15));
        serviceStarted = true;
        heartbeat = Timer.periodic(const Duration(seconds: 15), (_) {
          unawaited(
            _channel.invokeMethod<void>('heartbeat').catchError((Object _) {}),
          );
        });
      }
      if (_stopReason != null) return true;
      final settings = await _loadSettings();
      final paragraphs = List<String>.from(article['paragraphs'] as List);
      final plan = settings.provider == SpeechProvider.microsoftDemo
          ? microsoftSpeechPlaybackPlan(paragraphs)
          : articleSpeechPlaybackPlan(paragraphs);
      total = plan.chunks.length;
      if (total == 0) throw StateError('专栏没有可朗读的正文');
      if (_stopReason != null) return true;
      if (Platform.isAndroid && serviceStarted) {
        await _channel.invokeMethod<void>('progress', {
          'done': 0,
          'total': total,
        });
      }
      phase = ArticleDownloadPhase.downloading;
      notifyListeners();
      await job.download(
        requestedSettings: settings,
        onProgress: (completed, count) {
          done = completed;
          total = count;
          notifyListeners();
          if (Platform.isAndroid && serviceStarted) {
            unawaited(
              _channel
                  .invokeMethod<void>('progress', {
                    'done': done,
                    'total': total,
                  })
                  .catchError((Object _) {}),
            );
          }
        },
      );
      if (_stopReason == null) phase = ArticleDownloadPhase.complete;
    } catch (failure) {
      if (Platform.isAndroid && !serviceStarted) {
        try {
          await _channel.invokeMethod<void>('abortStart');
        } catch (_) {}
      }
      if (_stopReason == null) {
        error = failure is StateError
            ? failure.message.toString()
            : failure.toString();
        phase = ArticleDownloadPhase.failed;
      }
    } finally {
      heartbeat?.cancel();
      if (_stopReason != null) {
        phase = _stopReason == 'cancel'
            ? ArticleDownloadPhase.cancelled
            : ArticleDownloadPhase.paused;
      }
      try {
        await job.dispose();
      } catch (_) {}
      if (serviceStarted && Platform.isAndroid) {
        final message = switch (phase) {
          ArticleDownloadPhase.complete => '下载完成',
          ArticleDownloadPhase.paused => '已暂停，可继续下载',
          ArticleDownloadPhase.cancelled => '已取消，已完成片段已保留',
          _ => '下载失败，请回到应用重试',
        };
        try {
          await _channel.invokeMethod<void>('finish', {'message': message});
        } catch (_) {}
      }
      _job = null;
      notifyListeners();
    }
    return true;
  }

  Future<void> stop({bool cancel = false}) async {
    if (!active || _stopReason != null) return;
    _stopReason = cancel ? 'cancel' : 'pause';
    phase = ArticleDownloadPhase.stopping;
    notifyListeners();
    await _job?.stop();
  }
}
