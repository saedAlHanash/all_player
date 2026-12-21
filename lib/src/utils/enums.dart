enum AllPlayerStatus {
  loading,
  playing,
  paused,
  error,
}

enum AllPlayerType {
  network,
  networkQualityUrls,
  file,
  asset,
  vimeo,
  youtube,
  youtubeIframe,
  youtubeWebView,
  rumbleIframe,
  dailymotion,
  odysee,
  odyseeWebView,
  vimeoPrivateVideos,
}

enum VideoPlatform {
  youtube,
  dailymotion,
  vimeo,
  odysee,
  rumble,
  network,
  unknown,
  ;

  bool get isYoutube => this == youtube;

  bool get isDailymotion => this == dailymotion;

  bool get isVimeo => this == vimeo;

  bool get isOdysee => this == odysee;

  bool get isRumble => this == rumble;

  bool get isNetwork => this == network;

  bool get isUnknown => this == unknown;
}

enum YoutubePlayMode {
  player,
  iframe,
  webview,
  ;

  bool get isPlayer => this == player;

  bool get isIframe => this == iframe;

  bool get isWebView => this == webview;
}

enum OdyseePlayMode {
  player,
  webview,
  ;

  bool get isPlayer => this == player;

  bool get isWebView => this == webview;
}

extension VideoPlatformDetector on String {
  /// Extracts the 11-character YouTube video ID from a URL or raw ID.
  String? get youtubeVideoId {
    final trimmed = trim();
    if (trimmed.isEmpty) return null;

    // 1. Direct 11-character video ID
    if (RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(trimmed)) {
      return trimmed;
    }

    // 2. Query param ?v= or &v=
    try {
      final uri = Uri.tryParse(trimmed);
      if (uri != null && uri.queryParameters.containsKey('v')) {
        final v = uri.queryParameters['v'];
        if (v != null && RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(v)) {
          return v;
        }
      }
    } catch (_) {}

    // 3. Match patterns like youtu.be/<id>, embed/<id>, shorts/<id>, live/<id>, watch?v=<id>
    final match = RegExp(
      r'(?:youtu\.be\/|youtube(?:-nocookie)?\.com\/(?:watch\?.*&?v=|embed\/|shorts\/|live\/|v\/))([A-Za-z0-9_-]{11})',
      caseSensitive: false,
    ).firstMatch(trimmed);

    if (match != null && match.groupCount >= 1) {
      return match.group(1);
    }

    // 4. Fallback search for any 11-char sequence if it looks like a YouTube URL
    if (trimmed.contains('youtube') || trimmed.contains('youtu.be')) {
      final fallback = RegExp(r'([A-Za-z0-9_-]{11})').firstMatch(trimmed);
      if (fallback != null) return fallback.group(1);
    }

    return trimmed;
  }

  /// Extracts the numeric Vimeo video ID from a URL or raw ID.
  String? get vimeoVideoId {
    final trimmed = trim();
    if (trimmed.isEmpty) return null;

    // 1. Pure numeric ID
    if (RegExp(r'^\d+$').hasMatch(trimmed)) {
      return trimmed;
    }

    // 2. Parse URI path segments for numeric segment
    try {
      final uri = Uri.tryParse(trimmed);
      if (uri != null) {
        final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
        for (final seg in segments) {
          if (RegExp(r'^\d+$').hasMatch(seg)) {
            return seg;
          }
        }
      }
    } catch (_) {}

    // 3. Regex matching
    final match = RegExp(r'vimeo(?:\.com)?\/(?:.*\/)?(\d+)', caseSensitive: false).firstMatch(trimmed);
    if (match != null && match.groupCount >= 1) {
      return match.group(1);
    }

    return trimmed;
  }

  /// Extracts privacy hash from a Vimeo URL if available (e.g. vimeo.com/12345/abcdef or ?h=abcdef).
  String? get vimeoVideoHash {
    final trimmed = trim();
    if (trimmed.isEmpty) return null;

    try {
      final uri = Uri.tryParse(trimmed);
      if (uri != null) {
        if (uri.queryParameters.containsKey('h')) {
          return uri.queryParameters['h'];
        }
        final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
        final idIndex = segments.indexWhere((s) => RegExp(r'^\d+$').hasMatch(s));
        if (idIndex != -1 && idIndex + 1 < segments.length) {
          final nextSeg = segments[idIndex + 1];
          if (RegExp(r'^[a-zA-Z0-9]+$').hasMatch(nextSeg)) {
            return nextSeg;
          }
        }
      }
    } catch (_) {}
    return null;
  }

  /// Extracts Dailymotion video ID from a URL or raw ID.
  String? get dailymotionVideoId {
    final trimmed = trim();
    if (trimmed.isEmpty) return null;

    // 1. Pure ID (alphanumeric, no slashes or query)
    if (RegExp(r'^[a-zA-Z0-9]{5,20}$').hasMatch(trimmed) && !trimmed.contains('/')) {
      return trimmed;
    }

    // 2. Parse URI
    try {
      final uri = Uri.tryParse(trimmed);
      if (uri != null) {
        final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
        if (uri.host.contains('dai.ly') && segments.isNotEmpty) {
          return segments.first;
        }
        final videoIndex = segments.indexOf('video');
        if (videoIndex != -1 && videoIndex + 1 < segments.length) {
          return segments[videoIndex + 1];
        }
        if (segments.isNotEmpty && RegExp(r'^[a-zA-Z0-9]{5,20}$').hasMatch(segments.last)) {
          return segments.last;
        }
      }
    } catch (_) {}

    // 3. Regex matching
    final match = RegExp(
      r'(?:dailymotion\.com\/(?:video|embed\/video|hub)\/|dai\.ly\/)([a-zA-Z0-9]+)',
      caseSensitive: false,
    ).firstMatch(trimmed);

    if (match != null && match.groupCount >= 1) {
      return match.group(1);
    }

    return trimmed;
  }

  /// Converts an Odysee share/embed/download URL or `lbry://` URI into a
  /// normalized `lbry://` URI suitable for Odysee's JSON-RPC proxy.
  String? get odyseeLbryUri {
    final trimmed = trim();
    if (trimmed.isEmpty) return null;

    if (trimmed.toLowerCase().startsWith('lbry://')) {
      return trimmed.replaceAll(':', '#').replaceFirst('lbry#//', 'lbry://');
    }

    try {
      final uri = Uri.tryParse(trimmed);
      if (uri != null && uri.host.toLowerCase().contains('odysee.com')) {
        final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
        if (segments.isEmpty) return null;

        // Handle $/download/<name>/<claim_id> and $/embed/<name>/<claim_id>
        if (segments.length >= 3 &&
            segments[0] == r'$' &&
            (segments[1] == 'download' || segments[1] == 'embed')) {
          final name = Uri.decodeComponent(segments[2]);
          final claimId = segments.length >= 4 ? Uri.decodeComponent(segments[3]) : '';
          return claimId.isNotEmpty ? 'lbry://$name#$claimId' : 'lbry://$name';
        }

        final path = segments.map((s) => Uri.decodeComponent(s).replaceAll(':', '#')).join('/');
        return 'lbry://$path';
      }
    } catch (_) {}

    return null;
  }

  /// Converts an Odysee share/download/embed URL into its clean `/$/embed/...` URL,
  /// preserving query parameters such as `signature` and `signature_ts`.
  String? get odyseeEmbedUrl {
    final trimmed = trim();
    if (trimmed.isEmpty) return null;

    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.host.toLowerCase().contains('odysee.com')) {
      return null;
    }

    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return null;

    String embedPath;
    if (segments.length >= 3 && segments[0] == r'$' && segments[1] == 'embed') {
      embedPath = uri.path;
    } else if (segments.length >= 3 &&
        segments[0] == r'$' &&
        segments[1] == 'download') {
      embedPath = r'/$/embed/' + segments.sublist(2).join('/');
    } else {
      embedPath = r'/$/embed/' + segments.join('/');
    }

    return uri.replace(path: embedPath).toString();
  }

  /// Extracts a Rumble video or embed ID from a Rumble URL or raw ID.
  String? get rumbleVideoId {
    final trimmed = trim();
    if (trimmed.isEmpty) return null;

    if (RegExp(r'^v[a-zA-Z0-9]{4,16}$').hasMatch(trimmed)) {
      return trimmed;
    }

    final embedMatch = RegExp(
      r'rumble\.com\/embed\/([a-zA-Z0-9]+)',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (embedMatch != null && embedMatch.groupCount >= 1) {
      return embedMatch.group(1);
    }

    final watchMatch = RegExp(
      r'rumble\.com\/(v[a-zA-Z0-9]+)',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (watchMatch != null && watchMatch.groupCount >= 1) {
      return watchMatch.group(1);
    }

    return trimmed;
  }

  /// Normalizes a Rumble embed/watch URL (or raw embed ID) for WebView loading.
  String? get rumbleWebViewUrl {
    final trimmed = trim();
    if (trimmed.isEmpty) return null;

    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      final lower = trimmed.toLowerCase();
      if (lower.contains('rumble.com/embed/')) return trimmed;
      if (lower.contains('rumble.com/')) return trimmed;
    }

    final id = rumbleVideoId;
    if (id == null || id.isEmpty) return null;
    return 'https://rumble.com/embed/$id/';
  }

  /// Automatically detects the platform and safely extracts the video ID.
  /// If unknown or direct network URL, returns the original string.
  String? get getVideoId {
    final platform = detectVideoPlatform;
    switch (platform) {
      case VideoPlatform.youtube:
        return youtubeVideoId;
      case VideoPlatform.vimeo:
        return vimeoVideoId;
      case VideoPlatform.dailymotion:
        return dailymotionVideoId;
      case VideoPlatform.odysee:
        return odyseeLbryUri;
      case VideoPlatform.rumble:
        return rumbleVideoId;
      case VideoPlatform.network:
      case VideoPlatform.unknown:
        return this;
    }
  }

  VideoPlatform get detectVideoPlatform {
    final trimmed = trim();
    if (trimmed.isEmpty) return VideoPlatform.unknown;

    final lower = trimmed.toLowerCase();

    // 1. Domain names matching
    if (lower.contains('youtube.com') || lower.contains('youtu.be') || lower.contains('youtube-nocookie.com')) {
      return VideoPlatform.youtube;
    }
    if (lower.contains('vimeo.com')) {
      return VideoPlatform.vimeo;
    }
    if (lower.contains('dailymotion.com') || lower.contains('dai.ly')) {
      return VideoPlatform.dailymotion;
    }
    if (lower.contains('odysee.com') || lower.contains('ody.sh') || lower.startsWith('lbry://')) {
      return VideoPlatform.odysee;
    }
    if (lower.contains('rumble.com')) {
      return VideoPlatform.rumble;
    }

    // 2. Direct video file extensions
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      if (lower.contains('.mp4') ||
          lower.contains('.m3u8') ||
          lower.contains('.mpd') ||
          lower.contains('.webm') ||
          lower.contains('.mov')) {
        return VideoPlatform.network;
      }
    }

    // 3. ID Patterns
    // Vimeo IDs are numeric
    if (int.tryParse(trimmed) != null) {
      return VideoPlatform.vimeo;
    }

    // YouTube 11-character video ID
    const youtubePattern = r'^[A-Za-z0-9_-]{11}$';
    if (RegExp(youtubePattern).hasMatch(trimmed)) {
      return VideoPlatform.youtube;
    }

    // Dailymotion alphanumeric video ID
    const dailymotionPattern = r'^[A-Za-z0-9]{6,20}$';
    if (RegExp(dailymotionPattern).hasMatch(trimmed)) {
      return VideoPlatform.dailymotion;
    }

    // Any other URL defaults to direct network
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return VideoPlatform.network;
    }

    return VideoPlatform.unknown;
  }
}
