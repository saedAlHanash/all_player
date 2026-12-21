import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:universal_html/html.dart' as uni_html;
import 'package:webview_flutter/webview_flutter.dart';

import '../all_player.dart';
import 'widgets/double_tap_icon.dart';
import 'widgets/material_icon_button.dart';

part 'widgets/animated_play_pause_icon.dart';
part 'widgets/core/overlays/mobile_bottomsheet.dart';
part 'widgets/core/overlays/mobile_overlay.dart';
part 'widgets/core/overlays/overlays.dart';
part 'widgets/core/overlays/web_dropdown_menu.dart';
part 'widgets/core/overlays/web_overlay.dart';
part 'widgets/core/all_core_player.dart';
part 'widgets/core/video_gesture_detector.dart';
part 'widgets/full_screen_view.dart';

class AllPlayer extends StatefulWidget {
  final AllPlayerController controller;
  final double frameAspectRatio;
  final double videoAspectRatio;
  final bool alwaysShowProgressBar;
  final bool matchVideoAspectRatioToFrame;
  final bool matchFrameAspectRatioToVideo;
  final AllProgressBarConfig progressBarConfig;
  final AllPlayerLabels playerLabels;
  final Widget Function(OverLayOptions options)? overlayBuilder;
  final Widget Function()? onVideoError;
  final Widget? videoTitle;
  final Color? backgroundColor;
  final DecorationImage? videoThumbnail;
  final Future<void> Function(bool isFullScreen)? onToggleFullScreen;
  final WidgetBuilder? onLoading;

  AllPlayer({
    required this.controller,
    super.key,
    this.frameAspectRatio = 16 / 9,
    this.videoAspectRatio = 16 / 9,
    this.alwaysShowProgressBar = true,
    this.progressBarConfig = const AllProgressBarConfig(),
    this.playerLabels = const AllPlayerLabels(),
    this.overlayBuilder,
    this.videoTitle,
    this.matchVideoAspectRatioToFrame = false,
    this.matchFrameAspectRatioToVideo = false,
    this.onVideoError,
    this.backgroundColor,
    this.videoThumbnail,
    this.onToggleFullScreen,
    this.onLoading,
  }) {
    _applyConfig();
  }

  static bool enableLogs = true;

  void _applyConfig() {
    controller.playerLabels = playerLabels;
    controller.alwaysShowProgressBar = alwaysShowProgressBar;
    controller.progressBarConfig = progressBarConfig;
    controller.overlayBuilder = overlayBuilder;
    controller.videoTitle = videoTitle;
    controller.videoThumbnail = videoThumbnail;
    controller.onToggleFullScreen = onToggleFullScreen;
    controller.onLoading = onLoading;
  }

  @override
  State<AllPlayer> createState() => _AllPlayerState();
}

class _AllPlayerState extends State<AllPlayer> {
  @override
  void initState() {
    super.initState();
    if (kIsWeb) {
      uni_html.document.onContextMenu.listen((event) => event.preventDefault());
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider.value(
      value: widget.controller,
      child: BlocBuilder<AllPlayerController, AllPlayerState>(
        builder: (context, state) {
          if (widget.controller.isIframe) {
            return _buildIframePlayer(state);
          }

          double frameAspectRatio = widget.frameAspectRatio;
          if (widget.matchFrameAspectRatioToVideo &&
              widget.controller.videoCtr?.value.isInitialized == true) {
            frameAspectRatio = widget.controller.videoCtr!.value.aspectRatio;
          }

          if (state.playerStatus == AllPlayerStatus.error) {
            return widget.onVideoError?.call() ?? _buildErrorWidget(frameAspectRatio);
          }

          final isInitialized =
              widget.controller.videoCtr?.value.isInitialized ?? false;

          return Center(
            child: ColoredBox(
              color: widget.backgroundColor ?? Colors.black,
              child: AspectRatio(
                aspectRatio: frameAspectRatio,
                child: isInitialized
                    ? _buildNativePlayer()
                    : _thumbnailAndLoadingWidget(state.thumbnailUrl),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildIframePlayer(AllPlayerState state) {
    final isRumble = widget.controller.isRumbleIframe;
    final isYoutubeWebView = widget.controller.isYoutubeWebView;
    final isOdyseeWebView = widget.controller.isOdyseeWebView;
    if (isRumble && widget.controller.rumbleWebViewController == null) {
      return Center(child: _buildLoading());
    }
    if (isYoutubeWebView && widget.controller.youtubeWebViewController == null) {
      return Center(child: _buildLoading());
    }
    if (isOdyseeWebView && widget.controller.odyseeWebViewController == null) {
      return Center(child: _buildLoading());
    }
    if (!isRumble &&
        !isYoutubeWebView &&
        !isOdyseeWebView &&
        widget.controller.youtubeIframeController == null) {
      return Center(child: _buildLoading());
    }
    final resumePos = state.resumePromptPosition;
    return Center(
      child: ColoredBox(
        color: widget.backgroundColor ?? Colors.black,
        child: AspectRatio(
          aspectRatio: widget.frameAspectRatio,
          child: Stack(
            children: [
              Positioned.fill(
                child: isRumble
                    ? WebViewWidget(
                        controller: widget.controller.rumbleWebViewController!,
                      )
                    : isYoutubeWebView
                        ? WebViewWidget(
                            controller: widget.controller.youtubeWebViewController!,
                          )
                        : isOdyseeWebView
                            ? WebViewWidget(
                                controller: widget.controller.odyseeWebViewController!,
                              )
                            : YoutubePlayer(
                                controller: widget.controller.youtubeIframeController!,
                                aspectRatio: widget.videoAspectRatio,
                              ),
              ),
              Positioned(
                right: 12,
                bottom: 52,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 250),
                  child: resumePos == null
                      ? const SizedBox.shrink()
                      : _buildResumePrompt(resumePos),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildResumePrompt(Duration position) {
    final formatted = widget.controller.calculateVideoDuration(position);
    return Material(
      key: const ValueKey('all_player_resume_prompt'),
      color: Colors.black.withValues(alpha: 0.85),
      borderRadius: BorderRadius.circular(24),
      elevation: 4,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            borderRadius: const BorderRadius.horizontal(left: Radius.circular(24)),
            onTap: widget.controller.acceptResumePrompt,
            child: Padding(
              padding: const EdgeInsets.only(left: 12, right: 8, top: 8, bottom: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.play_arrow_rounded,
                    color: Colors.white,
                    size: 18,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '${widget.playerLabels.resumeFrom} $formatted',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Container(
            width: 1,
            height: 16,
            color: Colors.white24,
          ),
          InkWell(
            borderRadius: const BorderRadius.horizontal(right: Radius.circular(24)),
            onTap: widget.controller.dismissResumePrompt,
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Icon(
                Icons.close_rounded,
                color: Colors.white70,
                size: 16,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNativePlayer() {
    final videoAspectRatio = widget.matchVideoAspectRatioToFrame
        ? (widget.controller.videoCtr?.value.aspectRatio ?? widget.videoAspectRatio)
        : widget.videoAspectRatio;

    return _AllCoreVideoPlayer(
      videoPlayerCtr: widget.controller.videoCtr!,
      videoAspectRatio: videoAspectRatio,
    );
  }

  Widget _buildErrorWidget(double aspectRatio) {
    return AspectRatio(
      aspectRatio: aspectRatio,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.warning,
              color: Colors.yellow,
              size: 32,
            ),
            const SizedBox(height: 20),
            Text(
              widget.controller.state.errorMessage ?? widget.playerLabels.error,
              style: const TextStyle(color: Colors.red),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLoading() {
    return widget.onLoading?.call(context) ??
        const Center(
          child: CircularProgressIndicator(
            backgroundColor: Colors.black87,
            color: Colors.white,
            strokeWidth: 2,
          ),
        );
  }

  /// Shows [AllPlayer.videoThumbnail] if given, otherwise the thumbnail the
  /// controller resolved (from cache or the platform API) behind the loader.
  Widget _thumbnailAndLoadingWidget(String? cachedThumbnailUrl) {
    final thumbnail = widget.videoThumbnail ??
        (cachedThumbnailUrl == null
            ? null
            : DecorationImage(
                image: NetworkImage(cachedThumbnailUrl),
                fit: BoxFit.cover,
              ));

    if (thumbnail == null) {
      return _buildLoading();
    }

    return SizedBox.expand(
      child: TweenAnimationBuilder<double>(
        builder: (context, value, child) => Opacity(
          opacity: value,
          child: child,
        ),
        tween: Tween<double>(begin: 0.2, end: 0.7),
        duration: const Duration(milliseconds: 400),
        child: DecoratedBox(
          decoration: BoxDecoration(image: thumbnail),
          child: Center(
            child: _buildLoading(),
          ),
        ),
      ),
    );
  }
}
