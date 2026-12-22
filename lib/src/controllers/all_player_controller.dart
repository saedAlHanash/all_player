import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:universal_html/html.dart' as uni_html;
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';
import 'package:youtube_player_flutter/youtube_player_flutter.dart'
    hide NavigationDecision;

import '../all_player.dart';
import '../cache/all_player_cache.dart';
import '../cache/all_player_video_cache.dart';
import '../models/all_player_config.dart';
import '../models/all_player_labels.dart';
import '../models/all_progress_bar_config.dart';
import '../models/overlay_options.dart';
import '../models/play_video_from.dart';
import '../models/vimeo_models.dart';
import '../utils/enums.dart';
import '../utils/logger.dart';
import '../utils/video_apis.dart';
import 'all_player_state.dart';

class AllPlayerController extends Cubit<AllPlayerState> {
  PlayVideoFrom playVideoFrom;
  AllPlayerConfig playerConfig;

  VideoPlayerController? videoCtr;
  YoutubePlayerController? youtubeIframeController;
  WebViewController? rumbleWebViewController;
  WebViewController? youtubeWebViewController;
  WebViewController? odyseeWebViewController;
  String? _rumbleAllowedEmbedPath;

  Timer? _overlayTimer;
  Timer? _leftDoubleTapTimer;
  Timer? _rightDoubleTapTimer;
  Timer? _hoverOverlayTimer;

  AllPlayerPrefs _prefs = const AllPlayerPrefs();
  DateTime _lastPositionSave = DateTime.fromMillisecondsSinceEpoch(0);
  static const _positionSaveInterval = Duration(seconds: 5);

  // YouTube iframe: last known position / duration, for resume.
  StreamSubscription<YoutubeVideoState>? _iframeStateSub;
  StreamSubscription<YoutubePlayerValue>? _iframeValueSub;
  Duration? _iframePosition;
  Duration _iframeDuration = Duration.zero;
  Timer? _resumePromptTimer;
  Duration? _pendingResumePosition;
  static const _resumePromptDuration = Duration(seconds: 5);

  int doubleTapForwardSeconds = 10;
  VoidCallback? onVideoQualityChanged;
  Future<void> Function(bool isFullScreen)? onToggleFullScreen;
  WidgetBuilder? onLoading;
  Widget Function(OverLayOptions options)? overlayBuilder;
  Widget? videoTitle;
  DecorationImage? videoThumbnail;
  AllProgressBarConfig progressBarConfig = const AllProgressBarConfig();
  AllPlayerLabels playerLabels = const AllPlayerLabels();
  bool alwaysShowProgressBar = true;

  static const List<String> videoPlaybackSpeeds = [
    '0.25x',
    '0.5x',
    '0.75x',
    '1x',
    '1.25x',
    '1.5x',
    '1.75x',
    '2x',
  ];

  AllPlayerController({
    required this.playVideoFrom,
    this.playerConfig = const AllPlayerConfig(),
  }) : super(const AllPlayerState());

  bool get isYoutubeIframe =>
      playVideoFrom.playerType == AllPlayerType.youtubeIframe;

  bool get isYoutubeWebView =>
      playVideoFrom.playerType == AllPlayerType.youtubeWebView;

  bool get isOdyseeWebView =>
      playVideoFrom.playerType == AllPlayerType.odyseeWebView;

  bool get isRumbleIframe =>
      playVideoFrom.playerType == AllPlayerType.rumbleIframe;

  bool get isIframe =>
      isYoutubeIframe || isYoutubeWebView || isOdyseeWebView || isRumbleIframe;

  String? get videoUrl => state.playingVideoUrl ?? playVideoFrom.dataSource;

  bool get isInitialised => isRumbleIframe
      ? (rumbleWebViewController != null)
      : isYoutubeWebView
      ? (youtubeWebViewController != null)
      : isOdyseeWebView
      ? (odyseeWebViewController != null)
      : isYoutubeIframe
      ? (youtubeIframeController != null)
      : (videoCtr?.value.isInitialized ?? false);

  bool get isVideoPlaying => isIframe
      ? (state.playerStatus == AllPlayerStatus.playing)
      : (videoCtr?.value.isPlaying ?? false);

  bool get isVideoBuffering =>
      isIframe ? false : (videoCtr?.value.isBuffering ?? false);

  bool get isVideoLooping => state.isLooping;

  bool get isFullScreen => state.isFullScreen;

  bool get isMute => state.isMute;

  AllPlayerStatus get playerStatus => state.playerStatus;

  VideoPlayerValue? get videoPlayerValue => videoCtr?.value;

  AllPlayerType get videoPlayerType => playVideoFrom.playerType;

  /// Cache key of the current video, or `null` when caching is off / unsupported.
  String? get _cacheKey =>
      playerConfig.cacheEnabled ? playVideoFrom.cacheKey : null;

  Duration get totalVideoLength => state.videoDuration;

  Duration get currentVideoPosition => state.videoPosition;

  String get currentPlaybackSpeed => state.playbackSpeed;

  Future<void> initialise() async {
    emit(state.copyWith(playerStatus: AllPlayerStatus.loading));
    await _loadCachedExtras();
    if (isRumbleIframe) {
      await _initRumbleIframe();
    } else if (isYoutubeWebView) {
      await _initYoutubeWebView();
    } else if (isOdyseeWebView) {
      await _initOdyseeWebView();
    } else if (isYoutubeIframe) {
      await _initYoutubeIframe();
    } else {
      await _initVideoPlayer();
    }
  }

  /// Loads what is cached for this video so the UI can react immediately:
  /// the thumbnail (shown while loading) and the user's preferences.
  Future<void> _loadCachedExtras() async {
    final key = _cacheKey;
    if (key == null) return;

    if (playerConfig.rememberPreferences) {
      _prefs = await AllPlayerCache.prefs();
    }

    // Given by the app: remembered for the cache manager screen.
    unawaited(AllPlayerCache.saveTitle(key, playVideoFrom.title));
    final given = playVideoFrom.thumbnail ?? _youtubeThumbnail;
    if (given != null) unawaited(AllPlayerCache.saveThumbnail(key, given));

    final thumbnail = given ?? await AllPlayerCache.thumbnail(key);
    if (thumbnail != null && !isClosed) {
      emit(state.copyWith(thumbnailUrl: thumbnail));
    }
  }

  /// YouTube thumbnails are deterministic, no request or cache needed.
  String? get _youtubeThumbnail {
    final type = playVideoFrom.playerType;
    if (type != AllPlayerType.youtube &&
        type != AllPlayerType.youtubeIframe &&
        type != AllPlayerType.youtubeWebView)
      return null;
    final id = playVideoFrom.dataSource;
    return id == null ? null : 'https://img.youtube.com/vi/$id/hqdefault.jpg';
  }

  void _onThumbnail(String url) {
    final key = _cacheKey;
    if (key != null) unawaited(AllPlayerCache.saveThumbnail(key, url));
    if (!isClosed) emit(state.copyWith(thumbnailUrl: url));
  }

  Future<void> _initYoutubeIframe() async {
    try {
      final rawSource = playVideoFrom.dataSource ?? '';
      final videoId = rawSource.youtubeVideoId ?? rawSource;
      final key = _cacheKey;
      final resumeAt = key != null && playerConfig.resumePlayback
          ? await AllPlayerCache.position(key)
          : null;
      _pendingResumePosition = (resumeAt != null && resumeAt.inSeconds >= 3)
          ? resumeAt
          : null;
      youtubeIframeController = YoutubePlayerController.fromVideoId(
        videoId: videoId,
        autoPlay: playerConfig.autoPlay,
        params:
            playVideoFrom.youtubeParams ??
            YoutubePlayerParams(
              mute: false,
              enableCaption: false,
              strictRelatedVideos: false,
              showControls: true,
              showFullscreenButton: true,
              privacyEnhancedMode: false,
            ),
      );
      if (playerConfig.wakelockEnabled) {
        unawaited(WakelockPlus.enable().catchError((_) {}));
      }
      _listenIframeValue();
      _listenIframeProgress();
      emit(
        state.copyWith(
          playerStatus: AllPlayerStatus.playing,
          playingVideoUrl: rawSource,
        ),
      );
      allPlayerLog('YouTube IFrame player initialized');
    } catch (e) {
      emit(
        state.copyWith(
          playerStatus: AllPlayerStatus.error,
          errorMessage: e.toString(),
        ),
      );
      allPlayerLog('YouTube IFrame init error: $e');
    }
  }

  WebViewController _createWebViewController() {
    final PlatformWebViewControllerCreationParams params;
    if (WebViewPlatform.instance is WebKitWebViewPlatform) {
      params = WebKitWebViewControllerCreationParams(
        allowsInlineMediaPlayback: true,
        mediaTypesRequiringUserAction: const <PlaybackMediaTypes>{},
      );
    } else {
      params = const PlatformWebViewControllerCreationParams();
    }
    return WebViewController.fromPlatformCreationParams(params);
  }

  Future<void> _initYoutubeWebView() async {
    try {
      if (kIsWeb) {
        throw UnsupportedError('YouTube WebView embed is only supported on mobile platforms');
      }
      final rawSource = playVideoFrom.dataSource ?? '';
      final videoId = rawSource.youtubeVideoId ?? rawSource;
      if (videoId.isEmpty) {
        throw Exception('Invalid YouTube video ID: $rawSource');
      }

      final embedUri = Uri.parse(
        'https://www.youtube-nocookie.com/embed/$videoId?rel=0&modestbranding=1&iv_load_policy=3&playsinline=1&origin=https://www.youtube-nocookie.com${playerConfig.autoPlay ? '&autoplay=1' : ''}',
      );

      final key = _cacheKey;
      final resumeAt = key != null && playerConfig.resumePlayback
          ? await AllPlayerCache.position(key)
          : null;
      _pendingResumePosition = (resumeAt != null && resumeAt.inSeconds >= 3)
          ? resumeAt
          : null;

      final allowedPath = embedUri.path.toLowerCase();

      final controller = _createWebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(Colors.black)
        ..addJavaScriptChannel(
          'AllPlayerYouTube',
          onMessageReceived: (message) => _onRumbleJsMessage(message.message),
        )
        ..setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (request) {
              final url = request.url;
              final lower = url.toLowerCase();
              if (lower.startsWith('about:blank') ||
                  lower.startsWith('data:')) {
                return NavigationDecision.navigate;
              }
              final uri = Uri.tryParse(url);
              if (uri == null) return NavigationDecision.prevent;
              final host = uri.host.toLowerCase();

              // Keep user strictly locked to this video's embed URL only.
              if ((host.contains('youtube-nocookie.com') ||
                      host.contains('youtube.com')) &&
                  uri.path.toLowerCase() == allowedPath) {
                return NavigationDecision.navigate;
              }

              // Block navigating to YouTube watch page, channel, share, etc.
              return NavigationDecision.prevent;
            },
            onPageFinished: (_) {
              unawaited(_injectYoutubeWebViewBridge());
            },
          ),
        );

      youtubeWebViewController = controller;
      if (playerConfig.wakelockEnabled) {
        unawaited(WakelockPlus.enable().catchError((_) {}));
      }
      await controller.loadRequest(
        embedUri,
        headers: const {'Referer': 'https://www.youtube-nocookie.com/'},
      );

      emit(
        state.copyWith(
          playerStatus: playerConfig.autoPlay
              ? AllPlayerStatus.playing
              : AllPlayerStatus.paused,
          playingVideoUrl: rawSource,
        ),
      );
      allPlayerLog('YouTube WebView player initialized: $embedUri');
    } catch (e) {
      emit(
        state.copyWith(
          playerStatus: AllPlayerStatus.error,
          errorMessage: e.toString(),
        ),
      );
      allPlayerLog('YouTube WebView init error: $e');
    }
  }

  Future<void> _initOdyseeWebView() async {
    try {
      if (kIsWeb) {
        throw UnsupportedError(
          'Odysee WebView embed is only supported on mobile platforms',
        );
      }
      final rawSource = playVideoFrom.dataSource ?? '';
      final expanded = await VideoApis.expandOdyseeShortUrl(rawSource);
      final embedUrl = expanded.odyseeEmbedUrl ?? expanded;
      final embedUri = Uri.tryParse(embedUrl);
      if (embedUri == null || embedUrl.isEmpty) {
        throw Exception('Invalid Odysee URL: $rawSource');
      }

      final key = _cacheKey;
      final resumeAt = key != null && playerConfig.resumePlayback
          ? await AllPlayerCache.position(key)
          : null;
      _pendingResumePosition = (resumeAt != null && resumeAt.inSeconds >= 3)
          ? resumeAt
          : null;

      final allowedPath = embedUri.path.toLowerCase();

      final controller = _createWebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(Colors.black)
        ..addJavaScriptChannel(
          'AllPlayerOdysee',
          onMessageReceived: (message) => _onRumbleJsMessage(message.message),
        )
        ..setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (request) {
              final url = request.url;
              final lower = url.toLowerCase();
              if (lower.startsWith('about:blank') ||
                  lower.startsWith('data:')) {
                return NavigationDecision.navigate;
              }
              final uri = Uri.tryParse(url);
              if (uri == null) return NavigationDecision.prevent;
              final host = uri.host.toLowerCase();

              if (host.contains('odycdn.com') || host.contains('lbry.com')) {
                return NavigationDecision.navigate;
              }
              if (host.contains('odysee.com') &&
                  uri.path.toLowerCase() == allowedPath) {
                return NavigationDecision.navigate;
              }
              return NavigationDecision.prevent;
            },
            onPageFinished: (_) {
              unawaited(_injectOdyseeWebViewBridge());
            },
          ),
        );

      odyseeWebViewController = controller;
      if (playerConfig.wakelockEnabled) {
        unawaited(WakelockPlus.enable().catchError((_) {}));
      }
      await controller.loadRequest(embedUri);

      emit(
        state.copyWith(
          playerStatus: playerConfig.autoPlay
              ? AllPlayerStatus.playing
              : AllPlayerStatus.paused,
          playingVideoUrl: embedUrl,
        ),
      );
      allPlayerLog('Odysee WebView player initialized: $embedUri');
    } catch (e) {
      emit(
        state.copyWith(
          playerStatus: AllPlayerStatus.error,
          errorMessage: e.toString(),
        ),
      );
      allPlayerLog('Odysee WebView init error: $e');
    }
  }

  Future<void> _injectOdyseeWebViewBridge() async {
    final controller = odyseeWebViewController;
    if (controller == null) return;

    const script = r'''
(function() {
  if (window.__allPlayerOdyseeInstalled) return;
  window.__allPlayerOdyseeInstalled = true;

  window.open = function() { return null; };
  document.addEventListener('contextmenu', function(e) {
    e.preventDefault();
    e.stopPropagation();
  }, true);

  function clearCopyEvent(e) {
    try { if (e.clipboardData) e.clipboardData.setData('text/plain', ''); } catch (_) {}
    e.preventDefault();
    e.stopPropagation();
    e.stopImmediatePropagation();
  }
  document.addEventListener('copy', clearCopyEvent, true);
  document.addEventListener('cut', clearCopyEvent, true);

  try {
    if (navigator.clipboard) {
      navigator.clipboard.writeText = function() { return Promise.resolve(); };
      navigator.clipboard.write = function() { return Promise.resolve(); };
    }
  } catch (_) {}

  ['click', 'auxclick', 'pointerdown', 'mousedown'].forEach(function(evt) {
    document.addEventListener(evt, function(e) {
      const el = e.target && e.target.closest
        ? e.target.closest('a, [target="_blank"], [class*="logo" i], [class*="watermark" i], [aria-label*="odysee" i], [title*="odysee" i], [aria-label*="share" i], [title*="share" i], [aria-label*="copy" i]')
        : null;
      if (el) {
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
      }
    }, true);
  });

  const style = document.createElement('style');
  style.textContent = `
    html, body {
      background: #000 !important;
      margin: 0 !important;
      padding: 0 !important;
      overflow: hidden !important;
      -webkit-user-select: none !important;
      user-select: none !important;
    }
    a[href*="odysee.com"], a[target="_blank"],
    [class*="watermark" i], [class*="logo" i],
    [aria-label*="odysee" i], [title*="odysee" i],
    [aria-label*="share" i], [title*="share" i] {
      pointer-events: none !important;
      opacity: 0 !important;
    }
    video {
      object-fit: contain !important;
      background: #000 !important;
    }
  `;
  if (document.head) document.head.appendChild(style);

  function findVideo() {
    return document.querySelector('video');
  }

  function post(type, v) {
    try {
      if (window.AllPlayerOdysee && v) {
        window.AllPlayerOdysee.postMessage(JSON.stringify({
          type: type,
          currentTime: v.currentTime || 0,
          duration: isFinite(v.duration) ? v.duration : 0
        }));
      }
    } catch (e) {}
  }

  let boundVideo = null;
  function bind(v) {
    if (!v || v === boundVideo) return;
    boundVideo = v;
    v.setAttribute('playsinline', '');
    v.addEventListener('play', function() { post('play', v); });
    v.addEventListener('pause', function() { post('pause', v); });
    v.addEventListener('ended', function() { post('ended', v); });
    v.addEventListener('timeupdate', function() { post('timeupdate', v); });
    v.addEventListener('loadedmetadata', function() { post('timeupdate', v); });
  }

  window.__allPlayerOdysee = {
    play: function() { const v = findVideo(); if (v) v.play(); },
    pause: function() { const v = findVideo(); if (v) v.pause(); },
    seekTo: function(sec) { const v = findVideo(); if (v) v.currentTime = sec; },
    setVolume: function(vol) {
      const v = findVideo();
      if (!v) return;
      v.muted = vol <= 0;
      v.volume = Math.max(0, Math.min(1, vol));
    },
    setRate: function(rate) {
      const v = findVideo();
      if (v) v.playbackRate = rate;
    }
  };

  bind(findVideo());
  const observer = new MutationObserver(function() {
    const v = findVideo();
    if (v) bind(v);
  });
  if (document.documentElement) {
    observer.observe(document.documentElement, { childList: true, subtree: true });
  }
})();
''';

    try {
      await controller.runJavaScript(script);
      if (playerConfig.autoPlay) {
        await controller.runJavaScript('window.__allPlayerOdysee?.play();');
      }
    } catch (_) {}
  }

  Future<void> _injectYoutubeWebViewBridge() async {
    final controller = youtubeWebViewController;
    if (controller == null) return;

    const script = r'''
(function() {
  if (window.__allPlayerYoutubeInstalled) return;
  window.__allPlayerYoutubeInstalled = true;

  // Prevent popups / new tabs / long-press copy menu.
  window.open = function() { return null; };
  document.addEventListener('contextmenu', function(e) {
    e.preventDefault();
    e.stopPropagation();
  }, true);

  // Neutralize all clipboard copy mechanisms inside the player.
  function clearCopyEvent(e) {
    try {
      if (e.clipboardData) {
        e.clipboardData.setData('text/plain', '');
      }
    } catch (_) {}
    e.preventDefault();
    e.stopPropagation();
    e.stopImmediatePropagation();
  }
  document.addEventListener('copy', clearCopyEvent, true);
  document.addEventListener('cut', clearCopyEvent, true);

  try {
    if (navigator.clipboard) {
      navigator.clipboard.writeText = function() { return Promise.resolve(); };
      navigator.clipboard.write = function() { return Promise.resolve(); };
    }
  } catch (_) {}

  try {
    const origExecCommand = document.execCommand.bind(document);
    document.execCommand = function(cmd) {
      if (typeof cmd === 'string' && (cmd.toLowerCase() === 'copy' || cmd.toLowerCase() === 'cut')) {
        return true;
      }
      return origExecCommand.apply(document, arguments);
    };
  } catch (_) {}

  function isBlockedText(txt) {
    if (!txt) return false;
    const t = txt.toLowerCase();
    return (
      t.includes('copy debug') ||
      t.includes('debug info') ||
      t.includes('copy video url') ||
      t.includes('copy link') ||
      t.includes('copy') ||
      t.includes('نسخ') ||
      t.includes('تصحيح') ||
      t.includes('share') ||
      t.includes('مشاركة') ||
      t.includes('stats for nerds') ||
      t.includes('إحصائيات')
    );
  }

  function isBlockedControl(target) {
    if (!target || !target.closest) return false;
    const el = target.closest(
      'a, .ytp-youtube-button, .ytp-watermark, .ytp-share-button, ' +
      '.ytp-share-panel, .ytp-title, .ytp-title-link, .ytp-chrome-top, ' +
      '.ytp-watch-later-button, .ytp-copylink-button, .ytp-contextmenu, ' +
      '.ytp-pause-overlay, .ytp-endscreen-content, .ytp-ce-element, ' +
      '.html5-video-info-panel, .ytp-debug-info, .ytp-sfn, ' +
      '[aria-label*="copy" i], [title*="copy" i], [aria-label*="نسخ" i], ' +
      '[title*="نسخ" i], [aria-label*="share" i], [aria-label*="مشاركة" i], ' +
      '[aria-label*="debug" i], [title*="debug" i], [aria-label*="تصحيح" i], ' +
      '[aria-label*="stats for nerds" i], [title*="stats for nerds" i]'
    );
    if (el) return true;
    // Also block menu items inside desktop/mobile settings whose text matches.
    const menuItem = target.closest('.ytp-menuitem, [role="menuitem"], [role="option"], .ytm-menu-item');
    if (menuItem && isBlockedText(menuItem.textContent)) {
      return true;
    }
    return false;
  }

  ['click', 'auxclick', 'pointerdown', 'mousedown'].forEach(function(evt) {
    document.addEventListener(evt, function(e) {
      if (isBlockedControl(e.target)) {
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
      }
    }, true);
  });

  const style = document.createElement('style');
  style.textContent = `
    html, body {
      background: #000 !important;
      margin: 0 !important;
      padding: 0 !important;
      overflow: hidden !important;
      -webkit-user-select: none !important;
      user-select: none !important;
      -webkit-touch-callout: none !important;
    }
    .ytp-youtube-button, .ytp-watermark,
    .ytp-share-button, .ytp-share-panel,
    .ytp-watch-later-button, .ytp-copylink-button,
    .ytp-chrome-top, .ytp-title, .ytp-title-link,
    .ytp-pause-overlay, .ytp-endscreen-content,
    .ytp-ce-element, .ytp-contextmenu,
    .html5-video-info-panel, .ytp-debug-info, .ytp-sfn,
    [aria-label*="copy" i], [title*="copy" i],
    [aria-label*="نسخ" i], [title*="نسخ" i],
    [aria-label*="share" i], [aria-label*="مشاركة" i],
    [aria-label*="debug" i], [title*="debug" i],
    [aria-label*="تصحيح" i], [aria-label*="stats for nerds" i],
    [title*="stats for nerds" i] {
      display: none !important;
      visibility: hidden !important;
      opacity: 0 !important;
      pointer-events: none !important;
    }
  `;
  if (document.head) document.head.appendChild(style);

  function findVideo() {
    return document.querySelector('video');
  }

  function post(type, v) {
    try {
      if (window.AllPlayerYouTube && v) {
        window.AllPlayerYouTube.postMessage(JSON.stringify({
          type: type,
          currentTime: v.currentTime || 0,
          duration: isFinite(v.duration) ? v.duration : 0
        }));
      }
    } catch (e) {}
  }

  let boundVideo = null;
  function bind(v) {
    if (!v || v === boundVideo) return;
    boundVideo = v;
    v.setAttribute('playsinline', '');
    v.addEventListener('play', function() { post('play', v); });
    v.addEventListener('pause', function() { post('pause', v); });
    v.addEventListener('ended', function() { post('ended', v); });
    v.addEventListener('timeupdate', function() { post('timeupdate', v); });
    v.addEventListener('loadedmetadata', function() { post('timeupdate', v); });
  }

  window.__allPlayerYoutube = {
    play: function() { const v = findVideo(); if (v) v.play(); },
    pause: function() { const v = findVideo(); if (v) v.pause(); },
    seekTo: function(sec) { const v = findVideo(); if (v) v.currentTime = sec; },
    setVolume: function(vol) {
      const v = findVideo();
      if (!v) return;
      v.muted = vol <= 0;
      v.volume = Math.max(0, Math.min(1, vol));
    },
    setRate: function(rate) {
      const v = findVideo();
      if (v) v.playbackRate = rate;
    }
  };

  function hideBlockedDynamicElements() {
    try {
      const items = document.querySelectorAll('.ytp-menuitem, [role="menuitem"], [role="option"], .ytm-menu-item');
      for (const item of items) {
        if (isBlockedText(item.textContent)) {
          item.style.setProperty('display', 'none', 'important');
          item.style.setProperty('pointer-events', 'none', 'important');
        }
      }
      const dialogs = document.querySelectorAll('[role="dialog"], .ytp-dialog, .ytp-popup, .html5-video-info-panel');
      for (const d of dialogs) {
        const txt = (d.textContent || '').toLowerCase();
        if (txt.includes('copy debug') || txt.includes('debug info') || txt.includes('"afmt"') || txt.includes('docid')) {
          d.style.setProperty('display', 'none', 'important');
          d.style.setProperty('visibility', 'hidden', 'important');
          d.style.setProperty('pointer-events', 'none', 'important');
        }
      }
    } catch (_) {}
  }

  bind(findVideo());
  hideBlockedDynamicElements();
  const observer = new MutationObserver(function() {
    const v = findVideo();
    if (v) bind(v);
    hideBlockedDynamicElements();
  });
  if (document.documentElement) {
    observer.observe(document.documentElement, { childList: true, subtree: true });
  }
})();
''';

    try {
      await controller.runJavaScript(script);
      if (playerConfig.autoPlay) {
        await controller.runJavaScript('window.__allPlayerYoutube?.play();');
      }
    } catch (_) {}
  }

  Future<void> _initRumbleIframe() async {
    try {
      if (kIsWeb) {
        throw UnsupportedError(
          'Rumble WebView embed is only supported on mobile platforms',
        );
      }
      final rawUrl = playVideoFrom.dataSource ?? '';
      final targetUrl = rawUrl.rumbleWebViewUrl ?? rawUrl;
      final targetUri = Uri.tryParse(targetUrl);
      if (targetUri == null || targetUrl.isEmpty) {
        throw Exception('Invalid Rumble URL: $rawUrl');
      }

      final key = _cacheKey;
      final resumeAt = key != null && playerConfig.resumePlayback
          ? await AllPlayerCache.position(key)
          : null;
      _pendingResumePosition = (resumeAt != null && resumeAt.inSeconds >= 3)
          ? resumeAt
          : null;

      final allowedPath = targetUri.path.toLowerCase();
      final allowedId = rawUrl.rumbleVideoId?.toLowerCase();
      _rumbleAllowedEmbedPath = allowedPath.startsWith('/embed/') ? allowedPath : null;

      final controller = _createWebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(Colors.black)
        ..addJavaScriptChannel(
          'AllPlayerRumble',
          onMessageReceived: (message) => _onRumbleJsMessage(message.message),
        )
        ..setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (request) {
              final url = request.url;
              final lower = url.toLowerCase();
              if (lower.startsWith('about:blank') ||
                  lower.startsWith('data:')) {
                return NavigationDecision.navigate;
              }
              final uri = Uri.tryParse(url);
              if (uri == null) return NavigationDecision.prevent;
              final host = uri.host.toLowerCase();

              // Allow Cloudflare challenge assets / player CDN frames if needed.
              if (host.contains('challenges.cloudflare.com') ||
                  host.contains('cdn.rumble.cloud') ||
                  host.contains('1a-1791.com')) {
                return NavigationDecision.navigate;
              }

              // Keep user locked to this video or its embed URL.
              if (host.contains('rumble.com')) {
                final path = uri.path.toLowerCase();
                if (path == allowedPath ||
                    (_rumbleAllowedEmbedPath != null &&
                        path == _rumbleAllowedEmbedPath) ||
                    (path.startsWith('/embed/') &&
                        (allowedId == null || path.contains(allowedId)))) {
                  return NavigationDecision.navigate;
                }
              }

              // Block navigation away from the video (logo, channel, related links, etc.).
              return NavigationDecision.prevent;
            },
            onPageFinished: (_) {
              unawaited(_injectRumbleBridge());
            },
          ),
        );

      rumbleWebViewController = controller;
      if (playerConfig.wakelockEnabled) {
        unawaited(WakelockPlus.enable().catchError((_) {}));
      }
      await controller.loadRequest(targetUri);

      emit(
        state.copyWith(
          playerStatus: playerConfig.autoPlay
              ? AllPlayerStatus.playing
              : AllPlayerStatus.paused,
          playingVideoUrl: targetUrl,
        ),
      );
      allPlayerLog('Rumble WebView player initialized: $targetUrl');
    } catch (e) {
      emit(
        state.copyWith(
          playerStatus: AllPlayerStatus.error,
          errorMessage: e.toString(),
        ),
      );
      allPlayerLog('Rumble WebView init error: $e');
    }
  }

  void _onRumbleJsMessage(String raw) {
    if (isClosed) return;
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final type = data['type']?.toString();

      if (type == 'embedUrl') {
        final embedUrl = data['url']?.toString();
        if (embedUrl != null && embedUrl.isNotEmpty) {
          final embedUri = Uri.tryParse(embedUrl);
          if (embedUri != null &&
              embedUri.host.toLowerCase().contains('rumble.com') &&
              embedUri.path.toLowerCase().startsWith('/embed/')) {
            final newPath = embedUri.path.toLowerCase();
            if (_rumbleAllowedEmbedPath != newPath) {
              _rumbleAllowedEmbedPath = newPath;
              allPlayerLog('Rumble redirecting to clean embed: $embedUrl');
              unawaited(rumbleWebViewController?.loadRequest(embedUri));
            }
          }
        }
        return;
      }

      final posSec = (data['currentTime'] as num?)?.toDouble() ?? 0;
      final durSec = (data['duration'] as num?)?.toDouble() ?? 0;
      final position = Duration(milliseconds: (posSec * 1000).round());
      final duration = Duration(milliseconds: (durSec * 1000).round());

      _iframePosition = position;
      if (duration > Duration.zero) {
        _iframeDuration = duration;
      }

      if (type == 'play') {
        emit(
          state.copyWith(
            playerStatus: AllPlayerStatus.playing,
            videoPosition: position,
            videoDuration: duration > Duration.zero
                ? duration
                : state.videoDuration,
          ),
        );
        _maybeShowResumePrompt();
      } else if (type == 'pause' || type == 'ended') {
        _savePosition(force: true);
        emit(
          state.copyWith(
            playerStatus: AllPlayerStatus.paused,
            videoPosition: position,
            videoDuration: duration > Duration.zero
                ? duration
                : state.videoDuration,
          ),
        );
      } else if (type == 'timeupdate') {
        emit(
          state.copyWith(
            videoPosition: position,
            videoDuration: duration > Duration.zero
                ? duration
                : state.videoDuration,
          ),
        );
        _savePosition();
      }
    } catch (_) {}
  }

  void _maybeShowResumePrompt() {
    if (_pendingResumePosition == null || _resumePromptTimer != null) return;
    final target = _pendingResumePosition!;
    emit(state.copyWith(resumePromptPosition: target));
    _resumePromptTimer = Timer(const Duration(seconds: 8), dismissResumePrompt);
  }

  Future<void> _injectRumbleBridge() async {
    final controller = rumbleWebViewController;
    if (controller == null) return;

    const script = r'''
(function() {
  if (window.__allPlayerRumbleInstalled) return;
  window.__allPlayerRumbleInstalled = true;

  function findVideo() {
    return document.querySelector('video');
  }

  function post(type, v) {
    try {
      if (window.AllPlayerRumble && v) {
        window.AllPlayerRumble.postMessage(JSON.stringify({
          type: type,
          currentTime: v.currentTime || 0,
          duration: isFinite(v.duration) ? v.duration : 0
        }));
      }
    } catch (e) {}
  }

  // Block popups / new windows (e.g. clicking the Rumble logo in the corner).
  window.open = function() { return null; };

  function isBlockedControl(target) {
    if (!target || !target.closest) return false;
    const el = target.closest(
      'a, [target="_blank"], [class*="logo" i], [class*="watermark" i], [class*="brand" i], ' +
      '[aria-label*="rumble" i], [title*="rumble" i], [aria-label*="watch on" i], ' +
      '[title*="watch on" i], [data-action*="share" i], [class*="share" i]'
    );
    return !!el;
  }

  // Prevent logo / brand / link clicks from navigating or triggering overlays.
  ['click', 'auxclick', 'pointerdown', 'mousedown'].forEach(function(evt) {
    document.addEventListener(evt, function(e) {
      if (isBlockedControl(e.target)) {
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
      }
    }, true);
  });

  function findEmbedUrl() {
    // 1. JSON-LD embedUrl (most reliable on Rumble watch pages).
    const ldScripts = document.querySelectorAll('script[type="application/ld+json"]');
    for (const s of ldScripts) {
      const m = (s.textContent || '').match(/https?:\/\/(?:www\.)?rumble\.com\/embed\/[a-zA-Z0-9]+\/?/);
      if (m) return m[0].endsWith('/') ? m[0] : m[0] + '/';
    }
    // 2. Meta og:video / twitter:player.
    const metas = document.querySelectorAll('meta[property="og:video:url"], meta[name="twitter:player"]');
    for (const meta of metas) {
      const c = meta.getAttribute('content') || '';
      const m = c.match(/https?:\/\/(?:www\.)?rumble\.com\/embed\/[a-zA-Z0-9]+\/?/);
      if (m) return m[0].endsWith('/') ? m[0] : m[0] + '/';
    }
    // 3. oEmbed link href may contain ?url= or inline embed id in page HTML.
    const htmlMatch = (document.documentElement.innerHTML || '').match(/https?:\/\/(?:www\.)?rumble\.com\/embed\/([a-zA-Z0-9]+)\/?/);
    if (htmlMatch) return 'https://rumble.com/embed/' + htmlMatch[1] + '/';
    return null;
  }

  // If we landed on a full watch page, jump to the clean embed player only.
  if (!location.pathname.startsWith('/embed/')) {
    const embedUrl = findEmbedUrl();
    if (embedUrl && window.AllPlayerRumble) {
      window.AllPlayerRumble.postMessage(JSON.stringify({
        type: 'embedUrl',
        url: embedUrl
      }));
      return;
    }
  }

  function hideChrome() {
    const style = document.createElement('style');
    style.innerHTML = `
      html, body {
        background: #000 !important;
        margin: 0 !important;
        padding: 0 !important;
        overflow: hidden !important;
        width: 100vw !important;
        height: 100vh !important;
      }
      header, footer, nav, .site-header, .site-footer,
      .media-subscribe-and-notify, .media-by, .comments-section,
      .related-videos, .video-sidebar, aside, .newsletter, .rumbles-vote,
      [role="dialog"], .modal, .popup, .dialog, .rumble-modal,
      .overlay-modal, .sign-in-prompt, .follow-prompt {
        display: none !important;
        visibility: hidden !important;
        pointer-events: none !important;
      }
      a[href*="rumble.com"], a[target="_blank"],
      [class*="rumble-logo" i], [class*="player-logo" i],
      [class*="video-logo" i], [class*="watermark" i],
      [aria-label*="watch on rumble" i], [title*="watch on rumble" i] {
        pointer-events: none !important;
        opacity: 0 !important;
        cursor: default !important;
      }
      [class*="logo" i], [class*="brand" i],
      [aria-label*="rumble" i], [title*="rumble" i] {
        pointer-events: none !important;
      }
      video {
        object-fit: contain !important;
        background: #000 !important;
      }
    `;
    if (document.head) document.head.appendChild(style);
  }

  hideChrome();

  let boundVideo = null;
  function bind(v) {
    if (!v || v === boundVideo) return;
    boundVideo = v;
    v.setAttribute('playsinline', '');
    v.addEventListener('play', function() { post('play', v); });
    v.addEventListener('pause', function() { post('pause', v); });
    v.addEventListener('ended', function() { post('ended', v); });
    v.addEventListener('timeupdate', function() { post('timeupdate', v); });
    v.addEventListener('loadedmetadata', function() { post('timeupdate', v); });

    // Make the player container fill the entire WebView above any page overlays.
    const container = v.closest('.videoPlayer') || v.closest('[class*="player"]') || v.parentElement;
    if (container) {
      container.style.position = 'fixed';
      container.style.inset = '0';
      container.style.width = '100vw';
      container.style.height = '100vh';
      container.style.maxWidth = '100vw';
      container.style.maxHeight = '100vh';
      container.style.zIndex = '2147483647';
      container.style.background = '#000';
      container.style.margin = '0';
      container.style.padding = '0';
    }
  }

  window.__allPlayerRumble = {
    play: function() { const v = findVideo(); if (v) v.play(); },
    pause: function() { const v = findVideo(); if (v) v.pause(); },
    seekTo: function(sec) { const v = findVideo(); if (v) v.currentTime = sec; },
    setVolume: function(vol) {
      const v = findVideo();
      if (!v) return;
      v.muted = vol <= 0;
      v.volume = Math.max(0, Math.min(1, vol));
    },
    setRate: function(rate) {
      const v = findVideo();
      if (v) v.playbackRate = rate;
    }
  };

  bind(findVideo());
  const observer = new MutationObserver(function() {
    const v = findVideo();
    if (v) bind(v);
  });
  if (document.documentElement) {
    observer.observe(document.documentElement, { childList: true, subtree: true });
  }
})();
''';

    try {
      await controller.runJavaScript(script);
      if (playerConfig.autoPlay) {
        await controller.runJavaScript('window.__allPlayerRumble?.play();');
      }
    } catch (_) {}
  }

  Future<void> _initVideoPlayer() async {
    _proxied = false;
    try {
      final url = await _resolveVideoUrl();
      switch (playVideoFrom.playerType) {
        case AllPlayerType.network:
        case AllPlayerType.networkQualityUrls:
        case AllPlayerType.youtube:
        case AllPlayerType.vimeo:
        case AllPlayerType.vimeoPrivateVideos:
        case AllPlayerType.dailymotion:
        case AllPlayerType.odysee:
          videoCtr = _createNetworkController(
            url,
            quality: state.currentQuality,
          );
        case AllPlayerType.asset:
          videoCtr = VideoPlayerController.asset(
            playVideoFrom.dataSource!,
            closedCaptionFile: playVideoFrom.closedCaptionFile,
            package: playVideoFrom.package,
            videoPlayerOptions: playVideoFrom.videoPlayerOptions,
          );
        case AllPlayerType.file:
          if (kIsWeb) throw Exception('File does not support web');
          videoCtr = VideoPlayerController.file(
            playVideoFrom.file!,
            closedCaptionFile: playVideoFrom.closedCaptionFile,
            videoPlayerOptions: playVideoFrom.videoPlayerOptions,
          );
        case AllPlayerType.youtubeIframe:
        case AllPlayerType.youtubeWebView:
        case AllPlayerType.odyseeWebView:
        case AllPlayerType.rumbleIframe:
          return;
      }

      await _initializeWithFallback(url, quality: state.currentQuality);
      videoCtr!.addListener(_videoListener);

      if (playerConfig.isLooping) {
        await videoCtr!.setLooping(true);
      }

      await _restoreFromCache();

      if (playerConfig.autoPlay) {
        await play();
      } else {
        emit(
          state.copyWith(
            playerStatus: AllPlayerStatus.paused,
            videoDuration: videoCtr!.value.duration,
            playingVideoUrl: url,
          ),
        );
      }
      allPlayerLog('AllPlayer native controller initialized: $url');
    } catch (e) {
      emit(
        state.copyWith(
          playerStatus: AllPlayerStatus.error,
          errorMessage: e.toString(),
        ),
      );
      allPlayerLog('AllPlayer native init error: $e');
    }
  }

  /// True while the current controller plays through the local byte cache.
  bool _proxied = false;

  /// Whether the bytes of this source may go through [AllPlayerVideoCache].
  bool get _canCacheBytes {
    if (!playerConfig.cacheVideo || !AllPlayerVideoCache.isEnabled)
      return false;
    // Per-video headers cannot be forwarded to the origin through the proxy.
    if (_streamHeaders.isNotEmpty) return false;
    switch (playVideoFrom.playerType) {
      case AllPlayerType.network:
      case AllPlayerType.networkQualityUrls:
      case AllPlayerType.youtube:
      case AllPlayerType.vimeo:
      case AllPlayerType.dailymotion:
      case AllPlayerType.odysee:
        return true;
      default:
        return false;
    }
  }

  /// Headers sent to the stream itself. For youtube / vimeo / dailymotion the
  /// `httpHeaders` are meant for the platform API (e.g. a Vimeo token), the CDN
  /// stream does not need them, so they must not disable the byte cache.
  Map<String, String> get _streamHeaders {
    switch (playVideoFrom.playerType) {
      case AllPlayerType.youtube:
      case AllPlayerType.vimeo:
      case AllPlayerType.dailymotion:
        return const {};
      case AllPlayerType.odysee:
        // Unlisted Odysee streams (`ody.sh` or `?signature=...`) resolve to
        // `secure.odycdn.com`, which requires `Referer: https://odysee.com/`.
        // Plain public Odysee links stay on `player.odycdn.com` and keep byte caching.
        final src = (playVideoFrom.dataSource ?? '').toLowerCase();
        if (src.contains('ody.sh') || src.contains('signature=')) {
          return const {'Referer': 'https://odysee.com/'};
        }
        return const {};
      default:
        return playVideoFrom.httpHeaders;
    }
  }

  /// Every quality is a different file / media playlist, so it needs its own
  /// cache id (HLS variants would otherwise overwrite each other's segments).
  String? _videoCacheId(String url, int? quality) {
    // A network url without cacheId: the cache derives an id from the url.
    if (playVideoFrom.playerType == AllPlayerType.network &&
        playVideoFrom.cacheId == null) {
      return null;
    }
    final key = playVideoFrom.cacheKey;
    if (key == null) return null;
    return quality == null ? key : '$key@$quality';
  }

  VideoPlayerController _createNetworkController(
    String url, {
    int? quality,
    bool useCache = true,
  }) {
    var playUrl = url;
    _proxied = false;
    if (useCache && _canCacheBytes) {
      final proxied = AllPlayerVideoCache.playableUrl(
        url,
        videoId: _videoCacheId(url, quality),
        title: playVideoFrom.title,
      );
      if (proxied != null) {
        playUrl = proxied;
        _proxied = true;
      }
    }

    return VideoPlayerController.networkUrl(
      Uri.parse(playUrl),
      closedCaptionFile: playVideoFrom.closedCaptionFile,
      formatHint: playVideoFrom.formatHint,
      videoPlayerOptions: playVideoFrom.videoPlayerOptions,
      httpHeaders: _streamHeaders,
    );
  }

  /// Initialises [videoCtr]; if it plays through the local cache proxy and that
  /// fails (e.g. cleartext to localhost blocked), retries with the direct url.
  Future<void> _initializeWithFallback(String url, {int? quality}) async {
    try {
      await videoCtr!.initialize();
    } catch (e) {
      if (!_proxied) rethrow;
      allPlayerLog('video cache proxy failed, using the direct url: $e');
      await videoCtr?.dispose();
      videoCtr = _createNetworkController(
        url,
        quality: quality,
        useCache: false,
      );
      await videoCtr!.initialize();
    }
  }

  /// Applies the saved speed / volume and (optionally) resumes the video.
  Future<void> _restoreFromCache() async {
    final key = _cacheKey;
    if (key == null) return;

    if (playerConfig.rememberPreferences) {
      final speed = _prefs.speed;
      if (speed != null) setVideoPlayback(speed, persist: false);
      final volume = _prefs.volume;
      if (volume != null) await videoCtr?.setVolume(volume);
    }

    if (playerConfig.resumePlayback) {
      final saved = await AllPlayerCache.position(key);
      final duration = videoCtr?.value.duration ?? Duration.zero;
      if (saved != null && saved < duration) {
        await videoCtr?.seekTo(saved);
      }
    }
  }

  /// Returns cached stream urls when they are still valid, otherwise calls
  /// [fetch] and caches the result.
  Future<List<VideoQalityUrls>> _cachedStreams(
    Future<List<VideoQalityUrls>?> Function() fetch,
  ) async {
    final key = _cacheKey;
    if (key != null) {
      final cached = await AllPlayerCache.streams(key);
      if (cached != null) {
        allPlayerLog('stream urls loaded from cache: $key');
        return cached;
      }
    }

    final urls = await fetch() ?? [];
    if (key != null) unawaited(AllPlayerCache.saveStreams(key, urls));
    return urls;
  }

  Future<String> _resolveVideoUrl() async {
    switch (playVideoFrom.playerType) {
      case AllPlayerType.network:
        emit(state.copyWith(playingVideoUrl: playVideoFrom.dataSource));
        return playVideoFrom.dataSource!;
      case AllPlayerType.networkQualityUrls:
        return _pickQualityUrl(playVideoFrom.videoQualityUrls ?? []);
      case AllPlayerType.youtube:
        final videoId =
            playVideoFrom.dataSource?.youtubeVideoId ??
            playVideoFrom.dataSource!;
        final urls = await _cachedStreams(
          () =>
              VideoApis.getYoutubeVideoQualityUrls(videoId, playVideoFrom.live),
        );
        return _pickQualityUrl(urls);
      case AllPlayerType.vimeo:
        final videoId =
            playVideoFrom.dataSource?.vimeoVideoId ?? playVideoFrom.dataSource!;
        final hash =
            playVideoFrom.hash ?? playVideoFrom.dataSource?.vimeoVideoHash;
        final urls = await _cachedStreams(
          () => VideoApis.getVimeoVideoQualityUrls(
            videoId,
            hash,
            onThumbnail: _onThumbnail,
          ),
        );
        return _pickQualityUrl(urls);
      case AllPlayerType.vimeoPrivateVideos:
        final videoId =
            playVideoFrom.dataSource?.vimeoVideoId ?? playVideoFrom.dataSource!;
        final urls = await _cachedStreams(
          () => VideoApis.getVimeoPrivateVideoQualityUrls(
            videoId,
            playVideoFrom.httpHeaders,
          ),
        );
        return _pickQualityUrl(urls);
      case AllPlayerType.dailymotion:
        final videoId =
            playVideoFrom.dataSource?.dailymotionVideoId ??
            playVideoFrom.dataSource!;
        final token = playVideoFrom.token;
        final urls = await _cachedStreams(
          () => token != null
              ? VideoApis.getDailymotionVideoQualityUrls(videoId, token)
              : VideoApis.getDailymotionVideoQualityM3U8Urls(
                  videoId,
                  onThumbnail: _onThumbnail,
                ),
        );
        return _pickQualityUrl(urls);
      case AllPlayerType.odysee:
        final odyseeSource = playVideoFrom.dataSource!;
        final lowerSource = odyseeSource.toLowerCase();
        final isUnlistedSource =
            lowerSource.contains('ody.sh') || lowerSource.contains('signature=');
        final urls = isUnlistedSource
            ? (await VideoApis.getOdyseeVideoQualityUrls(
                    odyseeSource,
                    onThumbnail: _onThumbnail,
                  ) ??
                  const <VideoQalityUrls>[])
            : await _cachedStreams(
                () => VideoApis.getOdyseeVideoQualityUrls(
                  odyseeSource,
                  onThumbnail: _onThumbnail,
                ),
              );
        return _pickQualityUrl(urls);
      case AllPlayerType.asset:
      case AllPlayerType.file:
      case AllPlayerType.youtubeIframe:
      case AllPlayerType.youtubeWebView:
      case AllPlayerType.odyseeWebView:
      case AllPlayerType.rumbleIframe:
        return playVideoFrom.dataSource ?? '';
    }
  }

  String _pickQualityUrl(List<VideoQalityUrls> urls) {
    final sorted = List<VideoQalityUrls>.from(urls)
      ..removeWhere((e) => e.quality == 240 || (kIsWeb && e.quality == 144))
      ..sort((a, b) => a.quality.compareTo(b.quality));

    if (sorted.isEmpty) {
      throw Exception('Video quality list cannot be empty');
    }

    final fallback = sorted.first;
    VideoQalityUrls? picked;
    final priority = [
      if (playerConfig.rememberPreferences && _prefs.quality != null)
        _prefs.quality!,
      ...playerConfig.videoQualityPriority,
    ];
    for (final q in priority) {
      picked = sorted.firstWhere((e) => e.quality == q, orElse: () => fallback);
      if (picked != fallback) break;
    }
    picked ??= fallback;

    emit(
      state.copyWith(
        availableQualities: sorted,
        currentQuality: picked.quality,
        playingVideoUrl: picked.url,
      ),
    );
    return picked.url;
  }

  void _videoListener() {
    if (isClosed || videoCtr == null) return;
    final value = videoCtr!.value;
    if (!value.isInitialized) return;

    final AllPlayerStatus currentStatus;
    if (value.hasError) {
      currentStatus = AllPlayerStatus.error;
    } else if (value.isBuffering) {
      currentStatus = AllPlayerStatus.loading;
    } else if (value.isPlaying) {
      currentStatus = AllPlayerStatus.playing;
    } else {
      currentStatus = AllPlayerStatus.paused;
    }

    if (currentStatus == AllPlayerStatus.playing) _savePosition();

    emit(
      state.copyWith(
        playerStatus: currentStatus,
        videoPosition: value.position,
        videoDuration: value.duration,
        volume: value.volume,
        isMute: value.volume == 0,
        isLooping: value.isLooping,
        errorMessage: value.errorDescription,
      ),
    );
  }

  void _listenIframeValue() {
    final ctr = youtubeIframeController;
    if (ctr == null) return;
    unawaited(_iframeValueSub?.cancel());
    PlayerState? lastState;
    YoutubeError? lastError;
    _iframeValueSub = ctr.stream.listen((v) {
      if (v.playerState != lastState ||
          v.error != lastError ||
          v.loadError != null) {
        lastState = v.playerState;
        lastError = v.error;
        allPlayerLog(
          'YouTube IFrame state=${v.playerState} error=${v.error} loadError=${v.loadError?.description} time=${ctr.currentTime.toStringAsFixed(1)}s',
        );
      }
    });
  }

  /// Tracks the iframe player's position so it can be saved for resume.
  void _listenIframeProgress() {
    final ctr = youtubeIframeController;
    if (ctr == null || _cacheKey == null || !playerConfig.resumePlayback)
      return;
    unawaited(_iframeStateSub?.cancel());
    var askedDuration = false;
    _iframeStateSub = ctr.videoStateStream.listen((s) async {
      if (s.position <= Duration.zero) return;
      if (_pendingResumePosition != null) {
        if (state.resumePromptPosition == null) {
          _showResumePrompt(_pendingResumePosition!);
        }
        return;
      }
      _iframePosition = s.position;
      if (!askedDuration) {
        askedDuration = true;
        try {
          final seconds = await ctr.duration;
          if (seconds > 0)
            _iframeDuration = Duration(milliseconds: (seconds * 1000).round());
        } catch (_) {}
      }
      _savePosition();
    });
  }

  void _showResumePrompt(Duration position) {
    if (isClosed) return;
    _resumePromptTimer?.cancel();
    emit(state.copyWith(resumePromptPosition: position));
    _resumePromptTimer = Timer(_resumePromptDuration, dismissResumePrompt);
  }

  /// Seeks the YouTube iframe player to the cached resume position.
  void acceptResumePrompt() {
    _resumePromptTimer?.cancel();
    _resumePromptTimer = null;
    final target = _pendingResumePosition ?? state.resumePromptPosition;
    _pendingResumePosition = null;
    if (!isClosed && state.resumePromptPosition != null) {
      emit(state.copyWith(clearResumePrompt: true));
    }
    if (target != null && target.inSeconds > 0) {
      if (isRumbleIframe) {
        unawaited(
          rumbleWebViewController?.runJavaScript(
            'window.__allPlayerRumble?.seekTo(${target.inSeconds}); window.__allPlayerRumble?.play();',
          ),
        );
      } else if (isYoutubeWebView) {
        unawaited(
          youtubeWebViewController?.runJavaScript(
            'window.__allPlayerYoutube?.seekTo(${target.inSeconds}); window.__allPlayerYoutube?.play();',
          ),
        );
      } else if (isOdyseeWebView) {
        unawaited(
          odyseeWebViewController?.runJavaScript(
            'window.__allPlayerOdysee?.seekTo(${target.inSeconds}); window.__allPlayerOdysee?.play();',
          ),
        );
      } else {
        youtubeIframeController?.seekTo(
          seconds: target.inSeconds.toDouble(),
          allowSeekAhead: true,
        );
        youtubeIframeController?.playVideo();
      }
    }
  }

  /// Hides the resume prompt and continues playback from the beginning.
  void dismissResumePrompt() {
    _resumePromptTimer?.cancel();
    _resumePromptTimer = null;
    _pendingResumePosition = null;
    if (!isClosed && state.resumePromptPosition != null) {
      emit(state.copyWith(clearResumePrompt: true));
    }
  }

  /// Persists the position (throttled unless [force]) so the video can resume.
  void _savePosition({bool force = false}) {
    final key = _cacheKey;
    if (key == null || !playerConfig.resumePlayback) return;

    final Duration position;
    final Duration duration;
    if (isIframe) {
      if (_pendingResumePosition != null) return;
      final p = _iframePosition;
      if (p == null) return;
      position = p;
      duration = _iframeDuration;
    } else {
      final value = videoCtr?.value;
      if (value == null || !value.isInitialized) return;
      position = value.position;
      duration = value.duration;
    }

    final now = DateTime.now();
    if (!force && now.difference(_lastPositionSave) < _positionSaveInterval)
      return;
    _lastPositionSave = now;
    unawaited(AllPlayerCache.savePosition(key, position, duration));
  }

  void _savePrefs(AllPlayerPrefs prefs) {
    _prefs = prefs;
    if (_cacheKey != null && playerConfig.rememberPreferences) {
      unawaited(AllPlayerCache.savePrefs(prefs));
    }
  }

  Future<void> play() async {
    if (isRumbleIframe) {
      await rumbleWebViewController?.runJavaScript(
        'window.__allPlayerRumble?.play();',
      );
      emit(state.copyWith(playerStatus: AllPlayerStatus.playing));
    } else if (isYoutubeWebView) {
      await youtubeWebViewController?.runJavaScript(
        'window.__allPlayerYoutube?.play();',
      );
      emit(state.copyWith(playerStatus: AllPlayerStatus.playing));
    } else if (isOdyseeWebView) {
      await odyseeWebViewController?.runJavaScript(
        'window.__allPlayerOdysee?.play();',
      );
      emit(state.copyWith(playerStatus: AllPlayerStatus.playing));
    } else if (isYoutubeIframe) {
      youtubeIframeController?.playVideo();
      emit(state.copyWith(playerStatus: AllPlayerStatus.playing));
    } else {
      await videoCtr?.play();
      if (playerConfig.wakelockEnabled) {
        unawaited(WakelockPlus.enable().catchError((_) {}));
      }
      isShowOverlay(true);
      isShowOverlay(false, delay: const Duration(seconds: 1));
    }
  }

  Future<void> pause() async {
    if (isRumbleIframe) {
      await rumbleWebViewController?.runJavaScript(
        'window.__allPlayerRumble?.pause();',
      );
      _savePosition(force: true);
      emit(state.copyWith(playerStatus: AllPlayerStatus.paused));
    } else if (isYoutubeWebView) {
      await youtubeWebViewController?.runJavaScript(
        'window.__allPlayerYoutube?.pause();',
      );
      _savePosition(force: true);
      emit(state.copyWith(playerStatus: AllPlayerStatus.paused));
    } else if (isOdyseeWebView) {
      await odyseeWebViewController?.runJavaScript(
        'window.__allPlayerOdysee?.pause();',
      );
      _savePosition(force: true);
      emit(state.copyWith(playerStatus: AllPlayerStatus.paused));
    } else if (isYoutubeIframe) {
      youtubeIframeController?.pauseVideo();
      _savePosition(force: true);
      emit(state.copyWith(playerStatus: AllPlayerStatus.paused));
    } else {
      await videoCtr?.pause();
      _savePosition(force: true);
      if (playerConfig.wakelockEnabled) {
        unawaited(WakelockPlus.disable().catchError((_) {}));
      }
      isShowOverlay(true);
    }
  }

  void togglePlayPause() {
    isVideoPlaying ? pause() : play();
  }

  Future<void> seekTo(Duration moment) async {
    if (isRumbleIframe) {
      await rumbleWebViewController?.runJavaScript(
        'window.__allPlayerRumble?.seekTo(${moment.inSeconds});',
      );
    } else if (isYoutubeWebView) {
      await youtubeWebViewController?.runJavaScript(
        'window.__allPlayerYoutube?.seekTo(${moment.inSeconds});',
      );
    } else if (isOdyseeWebView) {
      await odyseeWebViewController?.runJavaScript(
        'window.__allPlayerOdysee?.seekTo(${moment.inSeconds});',
      );
    } else if (isYoutubeIframe) {
      youtubeIframeController?.seekTo(seconds: moment.inSeconds.toDouble());
    } else {
      await videoCtr?.seekTo(moment);
    }
  }

  Future<void> seekForward(Duration duration) async {
    await seekTo(currentVideoPosition + duration);
  }

  Future<void> seekBackward(Duration duration) async {
    await seekTo(currentVideoPosition - duration);
  }

  Future<void> setVolume(double volume) async {
    if (isRumbleIframe) {
      await rumbleWebViewController?.runJavaScript(
        'window.__allPlayerRumble?.setVolume($volume);',
      );
    } else if (isYoutubeWebView) {
      await youtubeWebViewController?.runJavaScript(
        'window.__allPlayerYoutube?.setVolume($volume);',
      );
    } else if (isOdyseeWebView) {
      await odyseeWebViewController?.runJavaScript(
        'window.__allPlayerOdysee?.setVolume($volume);',
      );
    } else if (isYoutubeIframe) {
      if (volume <= 0) {
        youtubeIframeController?.mute();
      } else {
        youtubeIframeController?.unMute();
      }
    } else {
      await videoCtr?.setVolume(volume);
    }
    emit(state.copyWith(volume: volume, isMute: volume <= 0));
    _savePrefs(_prefs.copyWith(volume: volume));
  }

  Future<void> mute() async => setVolume(0);

  Future<void> unMute() async => setVolume(1);

  Future<void> toggleVolume() async {
    state.isMute ? await unMute() : await mute();
  }

  void setVideoPlayback(String speed, {bool persist = true}) {
    final double pickedSpeed;
    if (speed == 'Normal' || speed == '1x') {
      pickedSpeed = 1.0;
    } else {
      pickedSpeed = double.tryParse(speed.split('x').first) ?? 1.0;
    }
    if (isRumbleIframe) {
      unawaited(
        rumbleWebViewController?.runJavaScript(
          'window.__allPlayerRumble?.setRate($pickedSpeed);',
        ),
      );
    } else if (isYoutubeWebView) {
      unawaited(
        youtubeWebViewController?.runJavaScript(
          'window.__allPlayerYoutube?.setRate($pickedSpeed);',
        ),
      );
    } else if (isOdyseeWebView) {
      unawaited(
        odyseeWebViewController?.runJavaScript(
          'window.__allPlayerOdysee?.setRate($pickedSpeed);',
        ),
      );
    } else if (isYoutubeIframe) {
      youtubeIframeController?.setPlaybackRate(pickedSpeed);
    } else {
      videoCtr?.setPlaybackSpeed(pickedSpeed);
    }
    emit(state.copyWith(playbackSpeed: speed));
    if (persist) _savePrefs(_prefs.copyWith(speed: speed));
  }

  Future<void> setLooping(bool isLooped) async {
    if (!isIframe) {
      await videoCtr?.setLooping(isLooped);
    }
    emit(state.copyWith(isLooping: isLooped));
  }

  Future<void> toggleLooping() async => setLooping(!state.isLooping);

  Future<void> changeVideoQuality(int? quality) async {
    if (quality == null || quality == state.currentQuality) return;
    final target = state.availableQualities.firstWhere(
      (e) => e.quality == quality,
      orElse: () => state.availableQualities.first,
    );

    final currentPosition = state.videoPosition;
    final currentSpeed = state.playbackSpeed;
    final oldCtr = videoCtr;

    emit(
      state.copyWith(
        playerStatus: AllPlayerStatus.loading,
        currentQuality: target.quality,
        playingVideoUrl: target.url,
      ),
    );

    oldCtr?.removeListener(_videoListener);

    var newCtr = _createNetworkController(target.url, quality: target.quality);
    try {
      await newCtr.initialize();
    } catch (e) {
      if (!_proxied) {
        oldCtr?.addListener(_videoListener);
        rethrow;
      }
      allPlayerLog('video cache proxy failed, using the direct url: $e');
      await newCtr.dispose();
      newCtr = _createNetworkController(
        target.url,
        quality: target.quality,
        useCache: false,
      );
      await newCtr.initialize();
    }

    videoCtr = newCtr;
    newCtr.addListener(_videoListener);
    await newCtr.seekTo(currentPosition);
    setVideoPlayback(currentSpeed);
    await play();

    if (oldCtr != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        oldCtr.dispose();
      });
    }

    _savePrefs(_prefs.copyWith(quality: target.quality));
    onVideoQualityChanged?.call();
  }

  void onLeftDoubleTap({int? seconds}) {
    isShowOverlay(true);
    _leftDoubleTapTimer?.cancel();
    _rightDoubleTapTimer?.cancel();

    final duration = (seconds ?? doubleTapForwardSeconds);
    final accumulated = state.leftDoubleTapDuration + duration;

    seekBackward(Duration(seconds: duration));
    emit(
      state.copyWith(
        isLeftDbTapIconVisible: true,
        isRightDbTapIconVisible: false,
        leftDoubleTapDuration: accumulated,
      ),
    );

    _leftDoubleTapTimer = Timer(const Duration(milliseconds: 600), () {
      if (isClosed) return;
      emit(
        state.copyWith(isLeftDbTapIconVisible: false, leftDoubleTapDuration: 0),
      );
      if (isVideoPlaying) {
        isShowOverlay(false);
      }
    });
  }

  void onRightDoubleTap({int? seconds}) {
    isShowOverlay(true);
    _rightDoubleTapTimer?.cancel();
    _leftDoubleTapTimer?.cancel();

    final duration = (seconds ?? doubleTapForwardSeconds);
    final accumulated = state.rightDoubleTapDuration + duration;

    seekForward(Duration(seconds: duration));
    emit(
      state.copyWith(
        isRightDbTapIconVisible: true,
        isLeftDbTapIconVisible: false,
        rightDoubleTapDuration: accumulated,
      ),
    );

    _rightDoubleTapTimer = Timer(const Duration(milliseconds: 600), () {
      if (isClosed) return;
      emit(
        state.copyWith(
          isRightDbTapIconVisible: false,
          rightDoubleTapDuration: 0,
        ),
      );
      if (isVideoPlaying) {
        isShowOverlay(false);
      }
    });
  }

  void isShowOverlay(bool val, {Duration? delay}) {
    _overlayTimer?.cancel();
    _overlayTimer = Timer(delay ?? Duration.zero, () {
      if (isClosed) return;
      if (state.isOverlayVisible != val) {
        emit(state.copyWith(isOverlayVisible: val));
      }
    });
  }

  void toggleVideoOverlay() {
    if (!state.isOverlayVisible) {
      emit(state.copyWith(isOverlayVisible: true));
      _overlayTimer?.cancel();
      _overlayTimer = Timer(const Duration(seconds: 3), () {
        if (!isClosed && isVideoPlaying) {
          emit(state.copyWith(isOverlayVisible: false));
        }
      });
    } else {
      emit(state.copyWith(isOverlayVisible: false));
    }
  }

  void showOverlay() => isShowOverlay(true);

  void hideOverlay() => isShowOverlay(false);

  void onOverlayHover() {
    if (kIsWeb) {
      _hoverOverlayTimer?.cancel();
      isShowOverlay(true);
      _hoverOverlayTimer = Timer(const Duration(seconds: 3), () {
        if (!isClosed && isVideoPlaying) {
          isShowOverlay(false);
        }
      });
    }
  }

  void onOverlayHoverExit() {
    if (kIsWeb) {
      isShowOverlay(false);
    }
  }

  Future<void> enableFullScreen(BuildContext context) async {
    if (state.isFullScreen) return;
    if (kIsWeb) {
      uni_html.document.documentElement?.requestFullscreen();
    }

    if (onToggleFullScreen != null) {
      await onToggleFullScreen!(true);
    } else {
      await Future.wait([
        SystemChrome.setPreferredOrientations([
          if (!kIsWeb) DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]),
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
      ]);
    }

    emit(state.copyWith(isFullScreen: true));

    await Navigator.of(context).push(
      PageRouteBuilder<dynamic>(
        fullscreenDialog: true,
        pageBuilder: (ctx, _, __) => FullScreenView(controller: this),
        reverseTransitionDuration: const Duration(milliseconds: 400),
        transitionsBuilder: (ctx, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );

    if (state.isFullScreen && context.mounted) {
      await disableFullScreen(context, enablePop: false);
    }
  }

  Future<void> disableFullScreen(
    BuildContext context, {
    bool enablePop = true,
  }) async {
    if (!state.isFullScreen) return;
    if (kIsWeb) {
      uni_html.document.exitFullscreen();
    }

    if (onToggleFullScreen != null) {
      await onToggleFullScreen!(false);
    } else {
      await Future.wait([
        SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
          DeviceOrientation.portraitDown,
        ]),
        if (defaultTargetPlatform != TargetPlatform.iOS) ...[
          SystemChrome.setPreferredOrientations(DeviceOrientation.values),
          SystemChrome.setEnabledSystemUIMode(
            SystemUiMode.manual,
            overlays: SystemUiOverlay.values,
          ),
        ],
      ]);
    }

    emit(state.copyWith(isFullScreen: false));
    if (enablePop && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  void toggleFullScreen(BuildContext context) {
    state.isFullScreen ? disableFullScreen(context) : enableFullScreen(context);
  }

  void onKeyBoardEvents({
    required KeyEvent event,
    required BuildContext context,
  }) {
    if (kIsWeb) {
      if (HardwareKeyboard.instance.isLogicalKeyPressed(
        LogicalKeyboardKey.space,
      )) {
        togglePlayPause();
      } else if (HardwareKeyboard.instance.isLogicalKeyPressed(
        LogicalKeyboardKey.keyM,
      )) {
        toggleVolume();
      } else if (HardwareKeyboard.instance.isLogicalKeyPressed(
        LogicalKeyboardKey.arrowLeft,
      )) {
        onLeftDoubleTap();
      } else if (HardwareKeyboard.instance.isLogicalKeyPressed(
        LogicalKeyboardKey.arrowRight,
      )) {
        onRightDoubleTap();
      } else if (HardwareKeyboard.instance.isLogicalKeyPressed(
        LogicalKeyboardKey.keyF,
      )) {
        toggleFullScreen(context);
      } else if (HardwareKeyboard.instance.isLogicalKeyPressed(
        LogicalKeyboardKey.escape,
      )) {
        if (state.isFullScreen) {
          disableFullScreen(context);
        }
      }
    }
  }

  String calculateVideoDuration(Duration duration) {
    final totalHour = duration.inHours == 0 ? '' : '${duration.inHours}:';
    final totalMinute = duration.toString().split(':')[1];
    final totalSeconds = (duration - Duration(minutes: duration.inMinutes))
        .inSeconds
        .toString()
        .padLeft(2, '0');
    return '$totalHour$totalMinute:$totalSeconds';
  }

  Future<void> changeVideo({
    required PlayVideoFrom playVideoFrom,
    AllPlayerConfig playerConfig = const AllPlayerConfig(),
  }) async {
    _savePosition(force: true);
    videoCtr?.removeListener(_videoListener);
    await videoCtr?.dispose();
    videoCtr = null;
    _resumePromptTimer?.cancel();
    _resumePromptTimer = null;
    _pendingResumePosition = null;
    await _iframeStateSub?.cancel();
    _iframeStateSub = null;
    await _iframeValueSub?.cancel();
    _iframeValueSub = null;
    _iframePosition = null;
    _iframeDuration = Duration.zero;
    youtubeIframeController?.close();
    youtubeIframeController = null;
    youtubeWebViewController = null;
    odyseeWebViewController = null;
    rumbleWebViewController = null;
    _rumbleAllowedEmbedPath = null;

    this.playVideoFrom = playVideoFrom;
    this.playerConfig = playerConfig;

    emit(const AllPlayerState());
    await initialise();
  }

  void addListener(VoidCallback listener) {
    videoCtr?.addListener(listener);
  }

  void removeListener(VoidCallback listener) {
    videoCtr?.removeListener(listener);
  }

  @override
  Future<void> close() {
    _overlayTimer?.cancel();
    _leftDoubleTapTimer?.cancel();
    _rightDoubleTapTimer?.cancel();
    _hoverOverlayTimer?.cancel();
    _resumePromptTimer?.cancel();
    _resumePromptTimer = null;
    _savePosition(force: true);
    _pendingResumePosition = null;
    unawaited(_iframeStateSub?.cancel());
    unawaited(_iframeValueSub?.cancel());
    videoCtr?.removeListener(_videoListener);
    videoCtr?.dispose();
    youtubeIframeController?.close();
    youtubeWebViewController = null;
    odyseeWebViewController = null;
    rumbleWebViewController = null;
    if (playerConfig.wakelockEnabled) {
      unawaited(WakelockPlus.disable().catchError((_) {}));
    }
    return super.close();
  }
}
