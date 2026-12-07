import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const String _viewType = 'flutter_youtube_player/player';
const String _channelPrefix = 'flutter_youtube_player/player_';

/// YouTube thumbnail URLs derived from a video ID.
@immutable
class ThumbnailSet {
  const ThumbnailSet(this.videoId);

  /// Video ID.
  final String videoId;

  /// Low resolution thumbnail URL.
  String get lowResUrl => 'https://img.youtube.com/vi/$videoId/default.jpg';

  /// Medium resolution thumbnail URL.
  String get mediumResUrl =>
      'https://img.youtube.com/vi/$videoId/mqdefault.jpg';

  /// High resolution thumbnail URL.
  String get highResUrl => 'https://img.youtube.com/vi/$videoId/hqdefault.jpg';

  /// Standard resolution thumbnail URL. Not always available.
  String get standardResUrl =>
      'https://img.youtube.com/vi/$videoId/sddefault.jpg';

  /// Maximum resolution thumbnail URL. Not always available.
  String get maxResUrl =>
      'https://img.youtube.com/vi/$videoId/maxresdefault.jpg';
}

/// YouTube IFrame Player API 返回的播放状态。
enum YouTubePlayerState {
  unstarted(-1),
  ended(0),
  playing(1),
  paused(2),
  buffering(3),
  cued(5),
  unknown(-999);

  const YouTubePlayerState(this.code);
  final int code;

  static YouTubePlayerState fromCode(int code) => values.firstWhere(
    (state) => state.code == code,
    orElse: () => YouTubePlayerState.unknown,
  );
}

/// 播放器当前状态的不可变快照。
///
/// 控制器通过 [ValueNotifier] 发布该对象，界面可以监听它来刷新播放进度、
/// 元数据和错误信息。
@immutable
class YouTubePlayerValue {
  const YouTubePlayerValue({
    required this.videoId,
    this.isReady = false,
    this.isAutoplayBlocked = false,
    this.state = YouTubePlayerState.unstarted,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.loadedFraction = 0,
    this.loadingProgress = 0,
    this.title,
    this.author,
    this.playbackQuality,
    this.playbackRate = 1,
    this.isMuted = false,
    this.volume = 100,
    this.isFullscreen = false,
    this.isPictureInPictureAvailable = false,
    this.isPictureInPicture = false,
    this.errorCode,
    this.errorMessage,
  });

  final String videoId;
  final bool isReady;
  final bool isAutoplayBlocked;
  final YouTubePlayerState state;
  final Duration position;
  final Duration duration;
  final double loadedFraction;
  final double loadingProgress;
  final String? title;
  final String? author;
  final String? playbackQuality;
  final double playbackRate;
  final bool isMuted;
  final int volume;
  final bool isFullscreen;
  final bool isPictureInPictureAvailable;
  final bool isPictureInPicture;
  final int? errorCode;
  final String? errorMessage;

  bool get hasError => errorCode != null || errorMessage != null;
  bool get isPlaying => state == YouTubePlayerState.playing;
  bool get isEmbeddingDisabled => errorCode == 101 || errorCode == 150;

  /// 创建包含指定变更的新快照。
  ///
  /// 可空字段无法用 `null` 表示“清除”，因此错误和视频元数据分别通过
  /// [clearError]、[clearMetadata] 显式重置。
  YouTubePlayerValue copyWith({
    String? videoId,
    bool? isReady,
    bool? isAutoplayBlocked,
    YouTubePlayerState? state,
    Duration? position,
    Duration? duration,
    double? loadedFraction,
    double? loadingProgress,
    String? title,
    String? author,
    String? playbackQuality,
    double? playbackRate,
    bool? isMuted,
    int? volume,
    bool? isFullscreen,
    bool? isPictureInPictureAvailable,
    bool? isPictureInPicture,
    int? errorCode,
    String? errorMessage,
    bool clearError = false,
    bool clearMetadata = false,
  }) => YouTubePlayerValue(
    videoId: videoId ?? this.videoId,
    isReady: isReady ?? this.isReady,
    isAutoplayBlocked: isAutoplayBlocked ?? this.isAutoplayBlocked,
    state: state ?? this.state,
    position: position ?? this.position,
    duration: duration ?? this.duration,
    loadedFraction: loadedFraction ?? this.loadedFraction,
    loadingProgress: loadingProgress ?? this.loadingProgress,
    title: clearMetadata ? null : title ?? this.title,
    author: clearMetadata ? null : author ?? this.author,
    playbackQuality: clearMetadata
        ? null
        : playbackQuality ?? this.playbackQuality,
    playbackRate: playbackRate ?? this.playbackRate,
    isMuted: isMuted ?? this.isMuted,
    volume: volume ?? this.volume,
    isFullscreen: isFullscreen ?? this.isFullscreen,
    isPictureInPictureAvailable:
        isPictureInPictureAvailable ?? this.isPictureInPictureAvailable,
    isPictureInPicture: isPictureInPicture ?? this.isPictureInPicture,
    errorCode: clearError ? null : errorCode ?? this.errorCode,
    errorMessage: clearError ? null : errorMessage ?? this.errorMessage,
  );
}

/// 管理 YouTube 播放器状态，并通过平台通道向原生播放器发送命令。
class FlutterYouTubePlayerController extends ValueNotifier<YouTubePlayerValue> {
  static int _nextPlaybackSessionId = 0;
  static const MethodChannel _handoverChannel =
      MethodChannel('flutter_youtube_player/handover');

  FlutterYouTubePlayerController({
    required String initialVideoId,
    this.autoPlay = false,
    Duration initialPosition = Duration.zero,
    bool muted = false,
  }) : super(
         YouTubePlayerValue(
           videoId: initialVideoId,
           position: initialPosition,
           isMuted: muted,
         ),
       ) {
    if (!isValidVideoId(initialVideoId)) {
      throw ArgumentError.value(
        initialVideoId,
        'initialVideoId',
        'Must be an 11 character YouTube video ID',
      );
    }
    _validatePosition(initialPosition, 'initialPosition');
    _resetInitialPlayback(initialPosition);
    _wantsToPlay = autoPlay;
    _wantsMuted = muted;
  }

  final bool autoPlay;
  final int _playbackSessionId = ++_nextPlaybackSessionId;
  MethodChannel? _channel;
  int? _attachedViewId;

  // 原生视图尚未创建时，先缓存调用；通道连接后再按原顺序发送。
  final List<_PendingCommand> _pending = [];

  // 记录用户期望的播放状态，原生视图重建时会作为初始化参数传入。
  late bool _wantsToPlay;
  late bool _wantsMuted;
  bool _isChannelActivating = false;
  bool _reuseCurrentVideoOnNextAttach = false;
  bool _retainedWithoutView = false;
  Future<void>? _parkRequest;
  Duration? _resumePositionOnNextAttach;
  int _handoverRevision = 0;
  int _playbackStateEventRevision = 0;
  // 快照和交接中尚未确认的 playing 只同步 UI，不提前结束交接保护。
  int get playbackStateEventRevision => _playbackStateEventRevision;
  Object? _pictureInPictureRequest;
  bool _isEnteringPictureInPicture = false;

  // 递增该值会通知 Widget 丢弃旧平台视图并创建一个新实例。
  int _viewGeneration = 0;
  // 原生播放器检测到 3 -> -1 时，要求 Flutter 立即移除自定义遮罩。
  bool _nativeInitialOverlayDismissed = false;
  Duration _initialPlaybackPosition = Duration.zero;
  Duration? _initialPlaybackProgress;
  bool _initialPlaybackConfirmed = false;
  bool _disposed = false;

  static final RegExp _videoIdPattern = RegExp(r'^[A-Za-z0-9_-]{11}$');

  static bool isValidVideoId(String videoId) =>
      _videoIdPattern.hasMatch(videoId);

  // 每个平台视图拥有独立通道，避免多个播放器实例之间发生事件串扰。
  void _attach(int viewId) {
    _isChannelActivating = true;
    final channel = _attachChannel(viewId);
    if (channel == null) {
      _isChannelActivating = false;
      return;
    }
    unawaited(_activatePlatform(channel));
  }

  MethodChannel? _attachChannel(int viewId) {
    if (_disposed) return null;
    _channel?.setMethodCallHandler(null);
    final channel = MethodChannel('$_channelPrefix$viewId');
    _channel = channel;
    _attachedViewId = viewId;
    channel.setMethodCallHandler(_handleNativeEvent);
    return channel;
  }

  void _flushPending(MethodChannel channel) {
    final pending = List<_PendingCommand>.of(_pending);
    _pending.clear();
    if (pending.isEmpty) return;
    unawaited(_sendPendingInOrder(channel, pending));
  }

  Future<void> _activatePlatform(MethodChannel channel) async {
    final handoverRevision = _handoverRevision;
    try {
      // 原生端会复用 WebView，必须先绑定当前视频，再补发挂载前缓存的命令。
      await channel.invokeMethod<void>('activate', <String, Object>{
        'videoId': value.videoId,
        'autoplay': _wantsToPlay,
        'startSeconds': _seconds(_resumePositionOnNextAttach ?? value.position),
        'muted': _wantsMuted,
        'sessionId': _playbackSessionId,
        'reuseCurrentVideo': _reuseCurrentVideoOnNextAttach,
      });
      if (!_disposed && identical(channel, _channel)) {
        if (handoverRevision == _handoverRevision) {
          _retainedWithoutView = false;
          _reuseCurrentVideoOnNextAttach = false;
          _resumePositionOnNextAttach = null;
        }
        _isChannelActivating = false;
        _flushPending(channel);
      }
    } catch (error, stackTrace) {
      if (!identical(channel, _channel)) return;
      _isChannelActivating = false;
      final pending = List<_PendingCommand>.of(_pending);
      _pending.clear();
      for (final command in pending) {
        if (!command.completer.isCompleted) {
          command.completer.completeError(error, stackTrace);
        }
      }
    }
  }

  void _detach(int? viewId) {
    // 旧 PlatformView 的销毁可能晚于新宿主挂载，不能摘掉新视图的通道。
    if (viewId == null || viewId != _attachedViewId) return;
    _pictureInPictureRequest = null;
    _isEnteringPictureInPicture = false;
    _channel?.setMethodCallHandler(null);
    _channel = null;
    _attachedViewId = null;
    _isChannelActivating = false;
  }

  Future<void> _sendPendingInOrder(
    MethodChannel channel,
    List<_PendingCommand> commands,
  ) async {
    for (final command in commands) {
      try {
        await channel.invokeMethod<void>(command.method, command.arguments);
        command.completer.complete();
      } catch (error, stackTrace) {
        command.completer.completeError(error, stackTrace);
      }
    }
  }

  /// 加载一个视频；[autoplay] 为 `false` 时仅预载视频，等待后续播放命令。
  Future<void> load(
    String videoId, {
    bool autoplay = true,
    Duration initialPosition = Duration.zero,
  }) {
    if (!isValidVideoId(videoId)) {
      throw ArgumentError.value(
        videoId,
        'videoId',
        'Must be an 11 character YouTube video ID',
      );
    }
    _validatePosition(initialPosition, 'initialPosition');
    _resetInitialPlayback(initialPosition);
    _wantsToPlay = autoplay;
    _nativeInitialOverlayDismissed = false;
    value = value.copyWith(
      videoId: videoId,
      isReady: false,
      isAutoplayBlocked: false,
      state: YouTubePlayerState.unstarted,
      position: initialPosition,
      duration: Duration.zero,
      loadedFraction: 0,
      loadingProgress: 0,
      isPictureInPictureAvailable: false,
      isPictureInPicture: false,
      clearError: true,
      clearMetadata: true,
    );
    return _invoke('load', <String, Object>{
      'videoId': videoId,
      'autoplay': autoplay,
      'startSeconds': _seconds(initialPosition),
    });
  }

  Future<void> cue(String videoId) => load(videoId, autoplay: false);

  Future<void> play() {
    _wantsToPlay = true;
    return _invoke('play');
  }

  Future<void> pause() {
    _wantsToPlay = false;
    return _invoke('pause');
  }

  Future<void> reload() {
    _resetInitialPlayback(Duration.zero);
    _wantsToPlay = true;
    return _invoke('reload');
  }

  Future<void> suspend() {
    _retainedWithoutView = false;
    return _invoke('suspend');
  }

  /// 返回手势仅遮住画面，原生 WebView 继续持有播放会话直到新宿主接管。
  Future<void> parkForHandover() {
    final channel = _channel;
    if (_disposed || channel == null) {
      return Future<void>.value();
    }
    final revision = ++_handoverRevision;
    _retainedWithoutView = true;
    // activate 尚未返回时仍要排入同一通道，避免退出路由时漏掉保活命令。
    return _parkRequest = channel.invokeMethod<void>('parkForHandover').catchError(
      (Object error) {
        if (revision == _handoverRevision) _retainedWithoutView = false;
        debugPrint('YouTube playback park failed: $error');
      },
    );
  }

  /// 路由交接时下一视图优先接管已加载的同一视频，失效时仍正常重载。
  void reuseCurrentVideoOnNextAttach({required Duration resumePosition}) {
    _handoverRevision++;
    _reuseCurrentVideoOnNextAttach = true;
    _resumePositionOnNextAttach = resumePosition;
  }

  Future<void> _prewarm() => _invoke('prewarm');
  Future<void> resume() {
    _retainedWithoutView = false;
    return _invoke('resume', <String, Object>{'play': _wantsToPlay});
  }
  Future<void> exitFullscreen() => _invoke('exitFullscreen');

  /// 在 iOS 上进入系统画中画。
  ///
  /// 视频必须已经开始播放，且 [YouTubePlayerValue.isPictureInPictureAvailable]
  /// 为 `true`。Android 端目前会返回不支持错误。
  Future<void> enterPictureInPicture() => _setPictureInPicture(true);

  /// 退出 iOS 系统画中画并回到内嵌播放器。
  Future<void> exitPictureInPicture() => _setPictureInPicture(false);

  Future<void> _setPictureInPicture(bool active) async {
    final channel = _channel;
    // PiP 依赖当前视图与用户操作，不应排队到另一个视频或视图上执行。
    if (_disposed || channel == null || _isChannelActivating) {
      throw PlatformException(
        code: 'pip_unavailable',
        message: 'Player is not attached',
      );
    }
    if (_pictureInPictureRequest != null) {
      throw PlatformException(
        code: 'pip_in_progress',
        message: 'A PiP request is pending',
      );
    }
    final request = Object();
    _pictureInPictureRequest = request;
    _isEnteringPictureInPicture = active;
    notifyListeners();
    try {
      await channel.invokeMethod<void>(
        active ? 'enterPictureInPicture' : 'exitPictureInPicture',
      );
    } finally {
      if (identical(_pictureInPictureRequest, request)) {
        _pictureInPictureRequest = null;
        _isEnteringPictureInPicture = false;
        if (!_disposed) notifyListeners();
      }
    }
  }

  /// 使用系统支持的 YouTube 应用或浏览器打开当前视频。
  Future<void> openInYouTube() => _invoke('openInYouTube');

  Future<void> mute() {
    _wantsMuted = true;
    value = value.copyWith(isMuted: true);
    return _invoke('mute');
  }

  Future<void> unmute() {
    _wantsMuted = false;
    value = value.copyWith(isMuted: false);
    return _invoke('unmute');
  }

  Future<void> setVolume(int volume) {
    if (volume < 0 || volume > 100) {
      throw RangeError.range(volume, 0, 100, 'volume');
    }
    value = value.copyWith(volume: volume);
    return _invoke('setVolume', <String, Object>{'volume': volume});
  }

  Future<void> setPlaybackRate(double rate) {
    if (!rate.isFinite || rate <= 0) {
      throw ArgumentError.value(
        rate,
        'rate',
        'Must be a finite positive value',
      );
    }
    value = value.copyWith(playbackRate: rate);
    return _invoke('setPlaybackRate', <String, Object>{'rate': rate});
  }

  /// 保留当前视频并重新创建原生播放器。
  void reinitialize({bool? autoplay, Duration? initialPosition}) {
    if (_disposed) return;
    if (initialPosition != null) {
      _validatePosition(initialPosition, 'initialPosition');
    }
    if (autoplay != null) _wantsToPlay = autoplay;
    _channel?.setMethodCallHandler(null);
    _channel = null;
    _attachedViewId = null;
    _isChannelActivating = false;
    _nativeInitialOverlayDismissed = false;
    _resetInitialPlayback(initialPosition ?? value.position);
    _viewGeneration++;
    value = value.copyWith(
      isReady: false,
      state: YouTubePlayerState.unstarted,
      position: initialPosition ?? value.position,
      duration: Duration.zero,
      loadedFraction: 0,
      loadingProgress: 0,
      isFullscreen: false,
      isPictureInPictureAvailable: false,
      isPictureInPicture: false,
      clearError: true,
      clearMetadata: true,
    );
  }

  Future<void> seekTo(Duration position) {
    _validatePosition(position, 'position');
    if (_isInitialPlaybackPending) _resetInitialPlayback(position);
    return _invoke('seekTo', <String, Object>{'seconds': _seconds(position)});
  }

  bool get _isInitialPlaybackPending =>
      _initialPlaybackPosition > Duration.zero && !_initialPlaybackConfirmed;

  void _resetInitialPlayback(Duration position) {
    _initialPlaybackPosition = position;
    _initialPlaybackProgress = null;
    _initialPlaybackConfirmed = false;
  }

  void _confirmInitialPlayback(Duration position, Duration duration) {
    if (!_isInitialPlaybackPending) return;
    // IFrame 没有首帧回调。仅使用真实 progress 事件，避免把构造器中预设的
    // position 或 seek 跳变当成已出画面；允许关键帧定位带来少量时间偏差。
    final target =
        duration > Duration.zero && duration < _initialPlaybackPosition
        ? duration
        : _initialPlaybackPosition;
    if (!value.isPlaying || position < target - const Duration(seconds: 2)) {
      _initialPlaybackProgress = null;
      return;
    }
    final previous = _initialPlaybackProgress;
    _initialPlaybackProgress = position;
    if (previous != null && position > previous) {
      _initialPlaybackConfirmed = true;
    }
  }

  Future<void> _invoke(String method, [Map<String, Object>? arguments]) {
    if (_disposed) return Future<void>.value();
    final channel = _channel;
    if (channel != null && !_isChannelActivating) {
      return channel.invokeMethod<void>(method, arguments);
    }

    // Widget 首次构建完成前也允许调用控制器，命令将在 _attach 中补发。
    final completer = Completer<void>();
    _pending.add(_PendingCommand(method, arguments, completer));
    return completer.future;
  }

  Future<void> _handleNativeEvent(MethodCall call) async {
    if (_disposed || call.method != 'event' || call.arguments is! Map) return;

    // 原生端统一通过 event 方法上报事件，再由 type 区分具体状态变化。
    final event = Map<Object?, Object?>.from(call.arguments as Map);
    switch (event['type']) {
      case 'ready':
        value = value.copyWith(
          isReady: true,
          loadingProgress: 1,
          clearError: true,
        );
      case 'state':
        final code = (event['value'] as num?)?.toInt() ?? -999;
        if (code != YouTubePlayerState.playing.code) {
          _initialPlaybackProgress = null;
        }
        if (event['isSnapshot'] != true && event['isHandoverPending'] != true) {
          _playbackStateEventRevision++;
        }
        if (event['hideInitialOverlay'] == true) {
          _nativeInitialOverlayDismissed = true;
        }
        value = value.copyWith(
          state: YouTubePlayerState.fromCode(code),
          isAutoplayBlocked: code == 1 ? false : null,
        );
      case 'progress':
        final position = _durationFromSeconds(event['position']);
        final duration = event['duration'] == null
            ? value.duration
            : _durationFromSeconds(event['duration']);
        _confirmInitialPlayback(position, duration);
        value = value.copyWith(
          position: position,
          duration: duration,
          loadedFraction: _fraction(event['loadedFraction']),
        );
      case 'loading':
        value = value.copyWith(loadingProgress: _fraction(event['value']));
      case 'pageFinished':
        value = value.copyWith(title: event['title'] as String?);
      case 'videoData':
        value = value.copyWith(
          title: event['title'] as String?,
          author: event['author'] as String?,
          duration: _durationFromSeconds(event['duration']),
        );
      case 'playbackQuality':
        value = value.copyWith(playbackQuality: event['value'] as String?);
      case 'playbackRate':
        value = value.copyWith(
          playbackRate: (event['value'] as num?)?.toDouble() ?? 1,
        );
      case 'audioState':
        final isMuted = event['isMuted'] as bool? ?? value.isMuted;
        final volume = (event['volume'] as num?)?.toInt();
        if (isMuted == value.isMuted &&
            (volume == null || volume == value.volume)) {
          return;
        }
        value = value.copyWith(
          isMuted: isMuted,
          volume: volume?.clamp(0, 100).toInt(),
        );
      case 'fullscreen':
        value = value.copyWith(isFullscreen: event['value'] as bool? ?? false);
      case 'pictureInPictureAvailability':
        value = value.copyWith(
          isPictureInPictureAvailable: event['value'] as bool? ?? false,
        );
      case 'pictureInPicture':
        value = value.copyWith(
          isPictureInPicture: event['value'] as bool? ?? false,
        );
      case 'autoplayBlocked':
        value = value.copyWith(isAutoplayBlocked: true);
      case 'youtubeError':
        final code = (event['code'] as num?)?.toInt();
        value = value.copyWith(
          errorCode: code,
          errorMessage: code == 101 || code == 150
              ? 'Video embedding is disabled by the owner'
              : 'YouTube playback error${code == null ? '' : ' ($code)'}',
        );
      case 'loadError':
        value = value.copyWith(
          isPictureInPictureAvailable: false,
          isPictureInPicture: false,
          isReady: false,
          errorMessage:
              event['message'] as String? ?? 'The player is unavailable',
        );
      case 'rendererGone':
        // WebView 渲染进程退出后废弃旧通道，并触发平台视图重新创建。
        _channel?.setMethodCallHandler(null);
        _channel = null;
        _pictureInPictureRequest = null;
        _isEnteringPictureInPicture = false;
        _viewGeneration++;
        _nativeInitialOverlayDismissed = false;
        value = value.copyWith(
          isPictureInPictureAvailable: false,
          isPictureInPicture: false,
          isReady: false,
          errorMessage:
              event['message'] as String? ?? 'The player is unavailable',
        );
    }
  }

  static Duration _durationFromSeconds(Object? raw) {
    final seconds = (raw as num?)?.toDouble() ?? 0;
    if (!seconds.isFinite || seconds <= 0) return Duration.zero;
    return Duration(
      microseconds: (seconds * Duration.microsecondsPerSecond).round(),
    );
  }

  static double _fraction(Object? raw) {
    final number = (raw as num?)?.toDouble() ?? 0;
    if (!number.isFinite) return 0;
    return number.clamp(0.0, 1.0).toDouble();
  }

  static double _seconds(Duration position) =>
      position.inMicroseconds / Duration.microsecondsPerSecond;

  static void _validatePosition(Duration position, String name) {
    if (position.isNegative) {
      throw ArgumentError.value(position, name, 'Must not be negative');
    }
  }

  @override
  void dispose() {
    if (_retainedWithoutView) {
      unawaited((_parkRequest ?? Future<void>.value()).then((_) =>
          _handoverChannel.invokeMethod<void>(
            'discard',
            <String, Object>{'sessionId': _playbackSessionId},
          )).catchError((Object error) {
        debugPrint('YouTube retained playback discard failed: $error');
      }));
    }
    _disposed = true;
    for (final command in _pending) {
      if (!command.completer.isCompleted) command.completer.complete();
    }
    _pending.clear();
    _channel?.setMethodCallHandler(null);
    _channel = null;
    _attachedViewId = null;
    _isChannelActivating = false;
    super.dispose();
  }
}

class _PendingCommand {
  const _PendingCommand(this.method, this.arguments, this.completer);

  final String method;
  final Map<String, Object>? arguments;
  final Completer<void> completer;
}

/// 在 Android 和 iOS 上承载原生 YouTube 播放器的平台视图。
class FlutterYouTubePlayer extends StatefulWidget {
  const FlutterYouTubePlayer({
    required this.controller,
    this.backgroundColor = Colors.black,
    this.showPlayPauseButton = false,
    this.continuePlaybackOnRouteExit = false,
    this.embeddingDisabledOverlay,
    this.gestureRecognizers = const <Factory<OneSequenceGestureRecognizer>>{},
    super.key,
  });

  final FlutterYouTubePlayerController controller;
  final Color backgroundColor;

  /// 是否在播放器中央显示跟随 YouTube 状态切换的播放/暂停按钮。
  ///
  /// 默认为 `false`；需要显示插件自带播放控件时设为 `true`。
  final bool showPlayPauseButton;

  /// 退出当前路由时保留原生播放，只遮住视频画面以减轻转场绘制。
  final bool continuePlaybackOnRouteExit;

  /// 禁止嵌入时覆盖在播放器上的自定义内容。
  ///
  /// 默认不显示覆盖内容。
  final Widget? embeddingDisabledOverlay;

  /// 交由原生平台视图处理的手势识别器集合。
  final Set<Factory<OneSequenceGestureRecognizer>> gestureRecognizers;

  @override
  State<FlutterYouTubePlayer> createState() => _FlutterYouTubePlayerState();
}

enum _NativePlayerMode { active, prewarmed, parked, suspended }

class _FlutterYouTubePlayerState extends State<FlutterYouTubePlayer>
    with WidgetsBindingObserver {
  // 延迟显示进度指示器，避免加载很快时出现短暂闪烁。
  static const _loadingIndicatorDelay = Duration(milliseconds: 120);
  static const _playPauseButtonVisibilityDuration = Duration(seconds: 4);

  late int _viewGeneration;
  late Key _platformViewKey;
  int? _platformViewId;
  Timer? _loadingIndicatorTimer;
  Timer? _playPauseButtonTimer;
  Animation<double>? _routeAnimation;
  Animation<double>? _secondaryRouteAnimation;
  NavigatorState? _navigator;
  late String _videoId;
  late YouTubePlayerState _playerState;
  YouTubePlayerState? _playPauseButtonState;
  bool _isInitialOverlayVisible = false;
  bool _isLoadingIndicatorVisible = false;
  bool _isPlayPauseButtonVisible = false;
  bool _hasPlaybackStarted = false;
  bool _hasExitedBufferingToUnstarted = false;
  bool _isAppSuspended = false;
  bool _isRouteExiting = false;
  bool _isRouteCovered = false;
  bool _isCoverRoutePopping = false;
  bool _isNavigationGestureInProgress = false;
  _NativePlayerMode _nativePlayerMode = _NativePlayerMode.active;

  @override
  void initState() {
    super.initState();
    _viewGeneration = widget.controller._viewGeneration;
    _platformViewKey = UniqueKey();
    final lifecycleState = WidgetsBinding.instance.lifecycleState;
    _isAppSuspended =
        lifecycleState != null && lifecycleState != AppLifecycleState.resumed;
    _resetPlaybackState();
    widget.controller.addListener(_handleControllerChange);
    WidgetsBinding.instance.addObserver(this);
    _syncLoadingIndicatorVisibility();
    _syncPlayPauseButtonVisibility(notify: false);
    _syncNativePlayerMode();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final navigator = Navigator.maybeOf(context);
    if (!identical(navigator, _navigator)) {
      _navigator?.userGestureInProgressNotifier.removeListener(
        _handleNavigationGestureChange,
      );
      _navigator = navigator;
      navigator?.userGestureInProgressNotifier.addListener(
        _handleNavigationGestureChange,
      );
      _handleNavigationGestureChange();
    }
    final route = ModalRoute.of(context);
    final animation = route?.animation;
    final secondaryAnimation = route?.secondaryAnimation;
    if (!identical(animation, _routeAnimation)) {
      _routeAnimation?.removeStatusListener(_handleRouteAnimationStatus);
      _routeAnimation = animation;
      animation?.addStatusListener(_handleRouteAnimationStatus);
      if (animation != null) _handleRouteAnimationStatus(animation.status);
    }
    if (!identical(secondaryAnimation, _secondaryRouteAnimation)) {
      _secondaryRouteAnimation?.removeStatusListener(
        _handleSecondaryRouteAnimationStatus,
      );
      _secondaryRouteAnimation?.removeListener(
        _handleSecondaryRouteAnimationValue,
      );
      _secondaryRouteAnimation = secondaryAnimation;
      secondaryAnimation?.addStatusListener(
        _handleSecondaryRouteAnimationStatus,
      );
      secondaryAnimation?.addListener(_handleSecondaryRouteAnimationValue);
      if (secondaryAnimation != null) {
        _handleSecondaryRouteAnimationStatus(secondaryAnimation.status);
      }
    }
  }

  @override
  void didUpdateWidget(FlutterYouTubePlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) return;
    oldWidget.controller.removeListener(_handleControllerChange);
    oldWidget.controller._detach(_platformViewId);
    _platformViewId = null;
    _viewGeneration = widget.controller._viewGeneration;
    _platformViewKey = UniqueKey();
    _loadingIndicatorTimer?.cancel();
    _loadingIndicatorTimer = null;
    _playPauseButtonTimer?.cancel();
    _playPauseButtonTimer = null;
    _playPauseButtonState = null;
    _isPlayPauseButtonVisible = false;
    _isInitialOverlayVisible = false;
    _isLoadingIndicatorVisible = false;
    _resetPlaybackState();
    widget.controller.addListener(_handleControllerChange);
    _syncLoadingIndicatorVisibility();
    _syncPlayPauseButtonVisibility(notify: false);
    _nativePlayerMode = _NativePlayerMode.active;
    _syncNativePlayerMode();
  }

  void _handleControllerChange() {
    if (!mounted) return;

    final playerReinitialized =
        _viewGeneration != widget.controller._viewGeneration;
    if (playerReinitialized) {
      // 更换 Key 强制 Flutter 销毁旧平台视图，并向原生端申请新实例。
      setState(() {
        _viewGeneration = widget.controller._viewGeneration;
        _platformViewKey = UniqueKey();
      });
      _hasPlaybackStarted = false;
      _hasExitedBufferingToUnstarted = false;
    }

    final value = widget.controller.value;
    final videoChanged = value.videoId != _videoId;
    if (videoChanged) {
      setState(() {
        _videoId = value.videoId;
        _hasPlaybackStarted = false;
        _hasExitedBufferingToUnstarted = false;
      });
    }
    if (!playerReinitialized &&
        !videoChanged &&
        _playerState == YouTubePlayerState.buffering &&
        value.state == YouTubePlayerState.unstarted) {
      _hasExitedBufferingToUnstarted = true;
    }
    _playerState = value.state;
    if (value.state == YouTubePlayerState.playing) {
      _hasPlaybackStarted = true;
    }
    _syncLoadingIndicatorVisibility();
    _syncPlayPauseButtonVisibility();
    _syncNativePlayerMode();
  }

  void _resetPlaybackState() {
    final value = widget.controller.value;
    _videoId = value.videoId;
    _playerState = value.state;
    _hasPlaybackStarted = value.state == YouTubePlayerState.playing;
    _hasExitedBufferingToUnstarted = false;
    _isInitialOverlayVisible = _shouldShowInitialOverlay(value);
  }

  bool _shouldShowInitialOverlay(YouTubePlayerValue value) {
    // 出错或自动播放被拦截时移除遮罩，露出原生播放器自身的提示画面。
    if (value.hasError ||
        value.isAutoplayBlocked ||
        value.state == YouTubePlayerState.ended) {
      return false;
    }
    // 非零位置起播时，playing 或 3 -> -1 都不能证明目标位置已稳定播放。
    // Flutter 封面继续遮住原生黑色背景，直到目标附近的播放进度开始推进。
    if (widget.controller._isInitialPlaybackPending) return true;
    if (_hasExitedBufferingToUnstarted ||
        widget.controller._nativeInitialOverlayDismissed) {
      return false;
    }
    return !_hasPlaybackStarted;
  }

  void _syncLoadingIndicatorVisibility() {
    final isLoading = _shouldShowInitialOverlay(widget.controller.value);
    if (!isLoading) {
      _hideCustomLoadingAndCover();
      return;
    }
    if (!_isInitialOverlayVisible && mounted) {
      setState(() => _isInitialOverlayVisible = true);
    }
    if (_isLoadingIndicatorVisible || _loadingIndicatorTimer != null) return;

    _loadingIndicatorTimer = Timer(_loadingIndicatorDelay, () {
      _loadingIndicatorTimer = null;
      if (!mounted) return;
      if (_shouldShowInitialOverlay(widget.controller.value)) {
        setState(() => _isLoadingIndicatorVisible = true);
      }
    });
  }

  void _hideCustomLoadingAndCover() {
    _loadingIndicatorTimer?.cancel();
    _loadingIndicatorTimer = null;
    if (!mounted ||
        (!_isInitialOverlayVisible && !_isLoadingIndicatorVisible)) {
      return;
    }
    setState(() {
      _isInitialOverlayVisible = false;
      _isLoadingIndicatorVisible = false;
    });
  }

  void _syncPlayPauseButtonVisibility({bool notify = true}) {
    final state = widget.controller.value.state;
    if (_playPauseButtonState == state) return;

    _playPauseButtonState = state;
    _playPauseButtonTimer?.cancel();
    _playPauseButtonTimer = null;
    final shouldShow =
        state == YouTubePlayerState.playing ||
        state == YouTubePlayerState.paused;
    if (notify && mounted) {
      setState(() => _isPlayPauseButtonVisible = shouldShow);
    } else {
      _isPlayPauseButtonVisible = shouldShow;
    }

    if (state != YouTubePlayerState.playing) return;
    _playPauseButtonTimer = Timer(_playPauseButtonVisibilityDuration, () {
      _playPauseButtonTimer = null;
      if (!mounted || _playPauseButtonState != YouTubePlayerState.playing) {
        return;
      }
      setState(() => _isPlayPauseButtonVisible = false);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // _isAppSuspended = state != AppLifecycleState.resumed;
    // _syncNativePlayerMode();
  }

  void _handleRouteAnimationStatus(AnimationStatus status) {
    // 路由反向动画开始时立即冻结原生画面，避免视频纹理与返回动画竞争。
    // 已确认退出的 dismissed 状态仍要保活到旧 PlatformView 完成解绑。
    final isExiting = status == AnimationStatus.reverse ||
        (widget.continuePlaybackOnRouteExit &&
            _isRouteExiting &&
            status == AnimationStatus.dismissed);
    if (_isRouteExiting == isExiting) return;
    _isRouteExiting = isExiting;
    _syncNativePlayerMode();
  }

  void _handleSecondaryRouteAnimationStatus(AnimationStatus status) {
    final isCovered = status != AnimationStatus.dismissed;
    final isCoverRoutePopping = status == AnimationStatus.reverse;
    if (_isRouteCovered == isCovered &&
        _isCoverRoutePopping == isCoverRoutePopping) {
      return;
    }
    _isRouteCovered = isCovered;
    _isCoverRoutePopping = isCoverRoutePopping;
    _syncNativePlayerMode();
  }

  void _handleSecondaryRouteAnimationValue() {
    if (!_isNavigationGestureInProgress || !_isRouteCovered) return;
    _syncNativePlayerMode();
  }

  void _handleNavigationGestureChange() {
    final isInProgress =
        _navigator?.userGestureInProgressNotifier.value ?? false;
    if (_isNavigationGestureInProgress == isInProgress) return;
    _isNavigationGestureInProgress = isInProgress;
    _syncNativePlayerMode();
  }

  void _syncNativePlayerMode() {
    final isInteractiveRouteExiting =
        _isNavigationGestureInProgress && !_isRouteCovered;
    final isInteractiveCoverRouteRevealing =
        _isNavigationGestureInProgress &&
        _isRouteCovered &&
        (_secondaryRouteAnimation?.value ?? 1) < 1;
    final isCoverRouteRevealing =
        _isCoverRoutePopping || isInteractiveCoverRouteRevealing;
    final keepAliveForPictureInPicture =
        widget.controller.value.isPictureInPicture ||
        widget.controller._isEnteringPictureInPicture;
    final isRouteExiting = _isRouteExiting || isInteractiveRouteExiting;
    final desiredMode =
        (_isAppSuspended && !keepAliveForPictureInPicture)
        ? _NativePlayerMode.suspended
        : isRouteExiting
        ? widget.continuePlaybackOnRouteExit
              ? _NativePlayerMode.parked
              : _NativePlayerMode.suspended
        : _isRouteCovered
        ? isCoverRouteRevealing
              ? _NativePlayerMode.prewarmed
              : _NativePlayerMode.suspended
        : _NativePlayerMode.active;
    if (_nativePlayerMode == desiredMode) return;
    _nativePlayerMode = desiredMode;

    switch (desiredMode) {
      case _NativePlayerMode.active:
        unawaited(widget.controller.resume());
      case _NativePlayerMode.prewarmed:
        unawaited(widget.controller._prewarm());
      case _NativePlayerMode.parked:
        unawaited(widget.controller.parkForHandover());
      case _NativePlayerMode.suspended:
        unawaited(widget.controller.suspend());
    }
  }

  @override
  void dispose() {
    _loadingIndicatorTimer?.cancel();
    _playPauseButtonTimer?.cancel();
    _routeAnimation?.removeStatusListener(_handleRouteAnimationStatus);
    _secondaryRouteAnimation?.removeStatusListener(
      _handleSecondaryRouteAnimationStatus,
    );
    _secondaryRouteAnimation?.removeListener(
      _handleSecondaryRouteAnimationValue,
    );
    _navigator?.userGestureInProgressNotifier.removeListener(
      _handleNavigationGestureChange,
    );
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.removeListener(_handleControllerChange);
    widget.controller._detach(_platformViewId);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final view = switch (defaultTargetPlatform) {
      TargetPlatform.android => AndroidView(
        key: _platformViewKey,
        viewType: _viewType,
        gestureRecognizers: widget.gestureRecognizers,
        onPlatformViewCreated: (viewId) {
          if (!mounted || !identical(widget.controller, controller)) return;
          _platformViewId = viewId;
          controller._attach(viewId);
        },
      ),
      TargetPlatform.iOS => UiKitView(
        key: _platformViewKey,
        viewType: _viewType,
        // 原生创建时即按会话接管，避免等待旧 PlatformView 的 deinit。
        creationParams: <String, Object>{
          'sessionId': controller._playbackSessionId,
          'videoId': controller.value.videoId,
          'reuseCurrentVideo': controller._reuseCurrentVideoOnNextAttach,
        },
        creationParamsCodec: const StandardMessageCodec(),
        gestureRecognizers: widget.gestureRecognizers,
        onPlatformViewCreated: (viewId) {
          if (!mounted || !identical(widget.controller, controller)) return;
          _platformViewId = viewId;
          controller._attach(viewId);
        },
      ),
      _ => throw UnsupportedError(
        'flutter_youtube_player supports Android and iOS only',
      ),
    };
    return ColoredBox(
      color: widget.backgroundColor,
      child: Stack(
        fit: StackFit.expand,
        children: [
          view,
          if (_isInitialOverlayVisible)
            IgnorePointer(
              child: Image.network(
                ThumbnailSet(_videoId).highResUrl,
                key: const ValueKey('player-cover'),
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) =>
                    ColoredBox(color: widget.backgroundColor),
              ),
            ),
          if (_isLoadingIndicatorVisible)
            const IgnorePointer(
              child: Center(
                child: _PlayerLoadingIndicator(key: ValueKey('player-loading')),
              ),
            ),
          if (widget.embeddingDisabledOverlay != null)
            ValueListenableBuilder<YouTubePlayerValue>(
              valueListenable: widget.controller,
              child: widget.embeddingDisabledOverlay,
              builder: (_, value, overlay) => value.isEmbeddingDisabled
                  ? overlay!
                  : const SizedBox.shrink(),
            ),
          if (widget.showPlayPauseButton && _isPlayPauseButtonVisible)
            ValueListenableBuilder<YouTubePlayerValue>(
              valueListenable: widget.controller,
              builder: (context, value, _) {
                final isPlaying = value.state == YouTubePlayerState.playing;
                final isPaused = value.state == YouTubePlayerState.paused;
                if (!isPlaying && !isPaused) return const SizedBox.shrink();

                return Center(
                  child: _PlayerPlayPauseButton(
                    isPlaying: isPlaying,
                    onPressed: () {
                      unawaited(
                        isPlaying
                            ? widget.controller.pause()
                            : widget.controller.play(),
                      );
                    },
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}

class _PlayerPlayPauseButton extends StatelessWidget {
  const _PlayerPlayPauseButton({
    required this.isPlaying,
    required this.onPressed,
  });

  final bool isPlaying;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final label = isPlaying ? '暂停' : '播放';
    return Material(
      key: const ValueKey('player-play-pause'),
      color: const Color.fromRGBO(0, 0, 0, 0.3),
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: IconButton(
        tooltip: label,
        constraints: const BoxConstraints.tightFor(width: 56, height: 56),
        padding: const EdgeInsets.all(10),
        onPressed: onPressed,
        icon: Image.asset(
          isPlaying
              ? 'assets/icons/player_pause.png'
              : 'assets/icons/player_play.png',
          package: 'flutter_youtube_player',
          width: 36,
          height: 36,
          excludeFromSemantics: true,
        ),
      ),
    );
  }
}

class _PlayerLoadingIndicator extends StatefulWidget {
  const _PlayerLoadingIndicator({super.key});

  @override
  State<_PlayerLoadingIndicator> createState() =>
      _PlayerLoadingIndicatorState();
}

class _PlayerLoadingIndicatorState extends State<_PlayerLoadingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _rotation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat();

  @override
  void dispose() {
    _rotation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Video loading',
      child: SizedBox.square(
        dimension: 36,
        child: RotationTransition(
          turns: _rotation,
          child: const RepaintBoundary(
            child: CircularProgressIndicator(
              value: 0.75,
              strokeWidth: 2,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}
