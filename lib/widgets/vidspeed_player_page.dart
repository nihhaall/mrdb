import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:mrdb/constens/keys.dart';
import 'package:mrdb/services/telegram_stream_service.dart';
import 'package:mrdb/widgets/mkv_stream_player_page.dart';

/// Resolves VidSpeed movie and TV episode streams and opens them directly in
/// MRDb's native [MkvStreamPlayerPage], automatically falling back to the
/// ad-shielded in-app WebView when needed or requested.
class VidspeedPlayerPage extends StatefulWidget {
  final dynamic tmdbId;
  final String title;
  final bool isTvSeries;
  final int seasonNumber;
  final int episodeNumber;
  final int? maxEpisodesInSeason;
  final void Function(int season, int episode)? onEpisodeChanged;
  final String? thumbnailUrl;
  final bool? isOwner;
  final bool preferNativePlayer;
  final StreamAudioSourceOption? initialAudioSource;

  const VidspeedPlayerPage({
    super.key,
    required this.tmdbId,
    required this.title,
    this.isTvSeries = false,
    this.seasonNumber = 1,
    this.episodeNumber = 1,
    this.maxEpisodesInSeason,
    this.onEpisodeChanged,
    this.thumbnailUrl,
    this.isOwner,
    this.preferNativePlayer = true,
    this.initialAudioSource,
  });

  static const Set<String> _blockedStreamHosts = {
    'doubleclick.net',
    'googlesyndication.com',
    'googleadservices.com',
    'google-analytics.com',
    'googletagmanager.com',
    'cloudflareinsights.com',
    'histats.com',
    'mc.yandex.ru',
    'popads.net',
    'popcash.net',
    'exoclick.com',
    'adsterra.com',
    'propellerads.com',
  };

  static const Set<String> _ignoredExtensions = {
    '.js',
    '.mjs',
    '.css',
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
    '.gif',
    '.svg',
    '.ico',
    '.woff',
    '.woff2',
    '.ttf',
    '.eot',
    '.vtt',
    '.srt',
    '.ass',
    '.ssa',
    '.ts',
    '.m4s',
    '.aac',
    '.mp3',
    '.wasm',
    '.map',
    '.html',
    '.htm',
  };

  static const List<String> _mediaExtensions = [
    '.m3u8',
    '.mp4',
    '.mkv',
    '.webm',
    '.mov',
    '.m4v',
  ];

  /// Returns `true` when [rawUrl] appears to be a playable video manifest or
  /// direct media file (and not an ad, tracker, image, script, or HLS chunk).
  static bool isPlayableStreamUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return false;

    final host = uri.host.toLowerCase();
    if (host.isEmpty) return false;
    for (final blocked in _blockedStreamHosts) {
      if (host == blocked || host.endsWith('.$blocked')) return false;
    }

    final lowerFull = trimmed.toLowerCase();
    if (lowerFull.contains('preroll') ||
        lowerFull.contains('vast') ||
        lowerFull.contains('vpaid')) {
      return false;
    }

    final lowerPath = uri.path.toLowerCase();
    if (lowerPath.endsWith('cno-proxy.php')) {
      final wrapped =
          uri.queryParameters['url'] ?? uri.queryParameters['u'] ?? '';
      if (wrapped.isEmpty) return false;
      final wrappedLower = wrapped.toLowerCase();
      for (final ext in _ignoredExtensions) {
        if (wrappedLower.contains('$ext?') || wrappedLower.endsWith(ext)) {
          return false;
        }
      }
      return _mediaExtensions.any(wrappedLower.contains);
    }

    for (final ext in _ignoredExtensions) {
      if (lowerPath.endsWith(ext)) return false;
    }

    for (final ext in _mediaExtensions) {
      if (lowerPath.endsWith(ext) ||
          lowerPath.contains('$ext/') ||
          lowerFull.contains('$ext?') ||
          lowerPath.contains(ext)) {
        return true;
      }
    }

    for (final key in const ['url', 'src', 'file', 'stream']) {
      final val = uri.queryParameters[key]?.toLowerCase() ?? '';
      if (val.isNotEmpty && _mediaExtensions.any(val.contains)) {
        final hasIgnored = _ignoredExtensions.any(
          (ext) => val.endsWith(ext) || val.contains('$ext?'),
        );
        if (!hasIgnored) return true;
      }
    }

    return false;
  }

  /// Filters request headers captured from WebView down to safe upstream HTTP
  /// headers accepted by `libmpv`, ensuring a valid `Referer`.
  static Map<String, String> sanitizeStreamHeaders(
    Map<String, String>? rawHeaders, {
    String? fallbackReferer,
  }) {
    final sanitized = <String, String>{};
    if (rawHeaders != null) {
      for (final entry in rawHeaders.entries) {
        final lowerKey = entry.key.trim().toLowerCase();
        final value = entry.value.trim();
        if (value.isEmpty) continue;
        switch (lowerKey) {
          case 'referer':
            sanitized['Referer'] = value;
          case 'origin':
            sanitized['Origin'] = value;
          case 'user-agent':
            sanitized['User-Agent'] = value;
          case 'cookie':
            sanitized['Cookie'] = value;
          case 'authorization':
            sanitized['Authorization'] = value;
        }
      }
    }
    if (!sanitized.containsKey('Referer') &&
        fallbackReferer != null &&
        fallbackReferer.trim().isNotEmpty) {
      sanitized['Referer'] = fallbackReferer.trim();
    }
    return sanitized;
  }

  /// Extracts alternate audio/dub server options from VidSpeed's
  /// `FSTREAM_PLAYER_SETTINGS` JSON embedded in the inner player HTML.
  static List<StreamAudioSourceOption> parseAudioSourcesFromHtml(
    String html, {
    required dynamic tmdbId,
    int season = 1,
    int episode = 1,
  }) {
    const defaultOption = StreamAudioSourceOption(
      id: 'default',
      label: 'Original / Default',
      url: null,
    );
    final marker = 'FSTREAM_PLAYER_SETTINGS';
    final markerIdx = html.indexOf(marker);
    if (markerIdx < 0) return const [defaultOption];
    final braceStart = html.indexOf('{', markerIdx);
    if (braceStart < 0) return const [defaultOption];

    var depth = 0;
    var inString = false;
    var escaped = false;
    int? braceEnd;
    for (var i = braceStart; i < html.length; i++) {
      final ch = html.codeUnitAt(i);
      if (escaped) {
        escaped = false;
        continue;
      }
      if (ch == 0x5C /* \ */) {
        escaped = true;
        continue;
      }
      if (ch == 0x22 /* " */) {
        inString = !inString;
        continue;
      }
      if (inString) continue;
      if (ch == 0x7B /* { */) {
        depth++;
      } else if (ch == 0x7D /* } */) {
        depth--;
        if (depth == 0) {
          braceEnd = i;
          break;
        }
      }
    }
    if (braceEnd == null) return const [defaultOption];

    try {
      final decoded = jsonDecode(html.substring(braceStart, braceEnd + 1));
      if (decoded is! Map) return const [defaultOption];
      final backups = decoded['backupServers'];
      if (backups is! List) return const [defaultOption];

      final tmdbStr = tmdbId.toString();
      final seasonStr = season.toString();
      final episodeStr = episode.toString();
      final seasonPad = seasonStr.padLeft(2, '0');
      final episodePad = episodeStr.padLeft(2, '0');

      final options = <StreamAudioSourceOption>[defaultOption];
      final seenUrls = <String>{};
      for (var i = 0; i < backups.length; i++) {
        final raw = backups[i];
        if (raw is! Map) continue;
        final label = (raw['label'] ?? '').toString().trim();
        var url = (raw['url'] ?? '').toString().trim();
        if (label.isEmpty || url.isEmpty) continue;
        url = url
            .replaceAll('{tmdb_id}', tmdbStr)
            .replaceAll('{season_pad}', seasonPad)
            .replaceAll('{episode_pad}', episodePad)
            .replaceAll('{season}', seasonStr)
            .replaceAll('{episode}', episodeStr);
        final uri = Uri.tryParse(url);
        if (uri == null ||
            (uri.scheme != 'http' && uri.scheme != 'https') ||
            !seenUrls.add(url)) {
          continue;
        }
        options.add(
          StreamAudioSourceOption(
            id: 'srv_${i}_${label.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_')}',
            label: label,
            url: url,
          ),
        );
      }

      // Prioritize dubbed / multi-language servers right after Default.
      int rankOption(StreamAudioSourceOption o) {
        if (o.id == 'default') return 0;
        final l = o.label.toLowerCase();
        if (l.contains('multi')) return 1;
        if (l.contains('dub') || l.contains('hindi') || l.contains('english')) {
          return 2;
        }
        return 3;
      }

      options.sort((a, b) => rankOption(a).compareTo(rankOption(b)));
      return options;
    } catch (_) {
      return const [defaultOption];
    }
  }

  /// Extracts individual audio languages embedded inside a Multi Language
  /// server page (e.g. Play4u `"languages":[{"id":1,"code":"en","name":"English"},...]`).
  static List<({String code, String name})> parseMultiAudioLanguagesFromHtml(
    String html,
  ) {
    final marker = RegExp(r'"languages"\s*:\s*\[');
    final match = marker.firstMatch(html);
    if (match == null) return const [];
    final arrayStart = match.end - 1;

    var depth = 0;
    var inString = false;
    var escaped = false;
    int? arrayEnd;
    for (var i = arrayStart; i < html.length; i++) {
      final ch = html.codeUnitAt(i);
      if (escaped) {
        escaped = false;
        continue;
      }
      if (ch == 0x5C /* \ */) {
        escaped = true;
        continue;
      }
      if (ch == 0x22 /* " */) {
        inString = !inString;
        continue;
      }
      if (inString) continue;
      if (ch == 0x5B /* [ */) {
        depth++;
      } else if (ch == 0x5D /* ] */) {
        depth--;
        if (depth == 0) {
          arrayEnd = i;
          break;
        }
      }
    }
    if (arrayEnd == null) return const [];

    try {
      final decoded = jsonDecode(html.substring(arrayStart, arrayEnd + 1));
      if (decoded is! List) return const [];
      final seen = <String>{};
      final out = <({String code, String name})>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final code = (item['code'] ?? '').toString().trim().toLowerCase();
        final name = (item['name'] ?? '').toString().trim();
        if (name.isEmpty) continue;
        final key = code.isNotEmpty ? code : name.toLowerCase();
        if (seen.add(key)) {
          out.add((code: code, name: name));
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// Fallback list of known VidSpeed servers built from TMDB ID when the
  /// server-list fetch fails or times out, so the picker always shows choices.
  static List<StreamAudioSourceOption> fallbackServersFor({
    required dynamic tmdbId,
    bool isTvSeries = false,
    int season = 1,
    int episode = 1,
  }) {
    final id = tmdbId.toString();
    final pathSeg = isTvSeries ? 'tv/$id/$season/$episode' : 'movie/$id';
    return [
      const StreamAudioSourceOption(
        id: 'default',
        label: 'Original / Default',
        url: null,
      ),
      StreamAudioSourceOption(
        id: 'srv_4k_server',
        label: '4K Server',
        url: 'https://embed.beamcube.top/embed/$pathSeg',
      ),
      StreamAudioSourceOption(
        id: 'srv_hd_max',
        label: 'HD Max Server',
        url: 'https://bingeapi.st/embed/$pathSeg',
      ),
      StreamAudioSourceOption(
        id: 'srv_flax',
        label: 'Flax Server',
        url: 'https://flaxmovies.xyz/embed/$pathSeg?autoPlay=true',
      ),
      StreamAudioSourceOption(
        id: 'srv_english_dub',
        label: 'English Dub',
        url:
            'https://nxsha.space/embed/$pathSeg?lang=en&sub=en&disable_dl_button=true&disable_app_ad=true&color=green',
        preferredLangCode: 'en',
        preferredLangName: 'English',
      ),
      StreamAudioSourceOption(
        id: 'srv_hindi_dub',
        label: 'Hindi Dub',
        url:
            'https://nxsha.space/embed/$pathSeg?lang=hi&sub=hi&server=MbPly-%5BMulti-Lang%5D&disable_dl_button=true&disable_app_ad=true&color=green',
        preferredLangCode: 'hi',
        preferredLangName: 'Hindi',
      ),
      StreamAudioSourceOption(
        id: 'srv_spanish_dub',
        label: 'Spanish Dub',
        url:
            'https://nxsha.space/embed/$pathSeg?lang=es&sub=es&server=MhPly-%5BMulti-Lang%5D&disable_dl_button=true&disable_app_ad=true&color=green',
        preferredLangCode: 'es',
        preferredLangName: 'Spanish',
      ),
      StreamAudioSourceOption(
        id: 'srv_french_dub',
        label: 'French Dub',
        url:
            'https://nxsha.space/embed/$pathSeg?lang=fr&sub=fr&server=MbPly-%5BMulti-Lang%5D&disable_dl_button=true&disable_app_ad=true&color=green',
        preferredLangCode: 'fr',
        preferredLangName: 'French',
      ),
      StreamAudioSourceOption(
        id: 'srv_tagalog_dub',
        label: 'Tagalog Dub',
        url:
            'https://nxsha.space/embed/$pathSeg?lang=tl&sub=tl&server=MhPly-%5BMulti-Lang%5D&disable_dl_button=true&disable_app_ad=true&color=green',
        preferredLangCode: 'tl',
        preferredLangName: 'Tagalog',
      ),
    ];
  }

  /// Fetches available servers (expanding Multi Language servers into individual
  /// languages) so the user can choose a server before playback starts.
  static Future<List<StreamAudioSourceOption>> fetchAvailableServers({
    required dynamic tmdbId,
    bool isTvSeries = false,
    int season = 1,
    int episode = 1,
  }) async {
    final fallback = fallbackServersFor(
      tmdbId: tmdbId,
      isTvSeries: isTvSeries,
      season: season,
      episode: episode,
    );
    final innerUrl = isTvSeries
        ? 'https://ww1.vidspeed.sbs/embed/tv/$tmdbId/$season/$episode'
        : 'https://ww1.vidspeed.sbs/embed/movie/$tmdbId';
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client
          .getUrl(Uri.parse(innerUrl))
          .timeout(const Duration(seconds: 6));
      req.headers.set(HttpHeaders.refererHeader, 'https://vidspeed.sbs/');
      req.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120.0.0.0 Mobile Safari/537.36',
      );
      final res = await req.close().timeout(const Duration(seconds: 6));
      if (res.statusCode != HttpStatus.ok) return fallback;
      final html = await res.transform(utf8.decoder).join();
      final base = parseAudioSourcesFromHtml(
        html,
        tmdbId: tmdbId,
        season: season,
        episode: episode,
      );
      if (base.length <= 1) return fallback;
      return await _expandMultiLanguageSources(client, base);
    } catch (_) {
      return fallback;
    } finally {
      client.close(force: true);
    }
  }

  static Future<List<StreamAudioSourceOption>> _expandMultiLanguageSources(
    HttpClient client,
    List<StreamAudioSourceOption> baseOptions,
  ) async {
    final expanded = <StreamAudioSourceOption>[];
    for (final opt in baseOptions) {
      final lowerLabel = opt.label.toLowerCase();
      final lowerUrl = (opt.url ?? '').toLowerCase();
      final isMultiServer = opt.url != null &&
          (lowerLabel.contains('multi') || lowerUrl.contains('play4u.org'));
      if (!isMultiServer) {
        expanded.add(opt);
        continue;
      }

      List<({String code, String name})> langs = const [];
      try {
        final req = await client
            .getUrl(Uri.parse(opt.url!))
            .timeout(const Duration(seconds: 6));
        req.headers.set(HttpHeaders.refererHeader, 'https://ww1.vidspeed.sbs/');
        req.headers.set(
          HttpHeaders.userAgentHeader,
          'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120.0.0.0 Mobile Safari/537.36',
        );
        final res = await req.close().timeout(const Duration(seconds: 6));
        if (res.statusCode == HttpStatus.ok) {
          final multiHtml = await res.transform(utf8.decoder).join();
          langs = parseMultiAudioLanguagesFromHtml(multiHtml);
        }
      } catch (_) {}

      if (langs.isEmpty) {
        expanded.add(opt);
      } else {
        for (final lang in langs) {
          final suffix = lang.code.isNotEmpty
              ? lang.code
              : lang.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');
          expanded.add(
            StreamAudioSourceOption(
              id: 'multi_lang_$suffix',
              label: lang.name,
              url: opt.url,
              preferredLangCode: lang.code.isNotEmpty ? lang.code : null,
              preferredLangName: lang.name,
            ),
          );
        }
      }
    }
    return expanded;
  }

  static const String _autoPlayAndProbeScript = r'''
(function() {
  if (window.__mrdbHooked) return;
  window.__mrdbHooked = true;
  function tryPlay() {
    var selectors = [
      '#fs-player-splash-btn',
      '.fs-player__splash-btn',
      '#fs-player-pause-cover-btn',
      'button.embed__go',
      '[data-go]',
      '#bigPlay',
      '.big-play',
      '.pl-center-btn',
      '[data-center-toggle]',
      '.vjs-big-play-button',
      '.plyr__control--overlaid',
      '.jw-display-icon-container',
      'button[aria-label^="Play" i]'
    ];
    for (var i = 0; i < selectors.length; i++) {
      var el = document.querySelector(selectors[i]);
      if (el && el.offsetParent !== null) {
        try { el.click(); } catch (_) {}
      }
    }
    var v = document.querySelector('video');
    if (v) {
      var s = v.currentSrc || v.src || '';
      if (s && s.indexOf('http') === 0) {
        window.__mrdbFoundMediaUrl = s;
        window.__mrdbMediaReady = v.readyState >= 1;
      }
    }
  }
  setTimeout(tryPlay, 250);
  setTimeout(tryPlay, 800);
  setTimeout(tryPlay, 1600);
  setTimeout(tryPlay, 2800);
  setTimeout(tryPlay, 4200);
})();
''';

  @override
  State<VidspeedPlayerPage> createState() => _VidspeedPlayerPageState();
}

class _VidspeedPlayerPageState extends State<VidspeedPlayerPage> {
  static const Color _kAccent = Color(0xFFF5B800);
  static const Color _kBg = Color(0xFF07080D);
  static const Duration _kResolveTimeout = Duration(seconds: 18);

  InAppWebViewController? _webController;
  late int _season;
  late int _episode;
  double _progress = 0;
  bool _isLoading = true;
  bool _isLandscape = false;
  bool _isWebFullscreen = false;
  int _blockedPopups = 0;
  String? _loadError;

  late bool _useWebFallback;
  bool _webviewActive = true;
  bool _capturedStream = false;
  bool _launchingNative = false;
  String _resolverStatus = 'Preparing MRDb Player...';
  Timer? _resolveTimeoutTimer;
  Timer? _jsProbeTimer;

  String? _overrideEmbedUrl;
  String? _preferredAudioLangCode;
  String? _preferredAudioLangName;

  @override
  void initState() {
    super.initState();
    _season = widget.seasonNumber;
    _episode = widget.episodeNumber;
    _overrideEmbedUrl = widget.initialAudioSource?.url;
    _preferredAudioLangCode = widget.initialAudioSource?.preferredLangCode;
    _preferredAudioLangName = widget.initialAudioSource?.preferredLangName;
    _useWebFallback = !widget.preferNativePlayer;
    if (widget.initialAudioSource != null &&
        widget.initialAudioSource!.id != 'default') {
      _resolverStatus =
          'Loading ${widget.initialAudioSource!.label}...';
    }
    if (!_useWebFallback) {
      _startResolveTimers();
    }
  }

  @override
  void dispose() {
    _cancelResolveTimers();
    _restorePortraitSystemUi();
    super.dispose();
  }

  String get _defaultEmbedUrl => widget.isTvSeries
      ? AppConstants.vidspeedTvEmbedUrl(widget.tmdbId, _season, _episode)
      : AppConstants.vidspeedMovieEmbedUrl(widget.tmdbId);

  String get _currentUrl => _overrideEmbedUrl ?? _defaultEmbedUrl;

  String get _displayTitle => widget.isTvSeries
      ? '${widget.title} • S$_season E$_episode'
      : widget.title;

  String get _progressKey => widget.isTvSeries
      ? 'vidspeed_tv_${widget.tmdbId}_s${_season}_e$_episode'
      : 'vidspeed_movie_${widget.tmdbId}';

  void _startResolveTimers() {
    _cancelResolveTimers();
    _resolveTimeoutTimer = Timer(_kResolveTimeout, () {
      if (!mounted || _capturedStream || _useWebFallback) return;
      _switchToWebFallback();
    });
    _jsProbeTimer = Timer.periodic(const Duration(milliseconds: 1200), (_) {
      if (!mounted || _capturedStream || _useWebFallback) return;
      _probeDomForVideo();
    });
  }

  void _cancelResolveTimers() {
    _resolveTimeoutTimer?.cancel();
    _resolveTimeoutTimer = null;
    _jsProbeTimer?.cancel();
    _jsProbeTimer = null;
  }

  Future<void> _probeDomForVideo() async {
    final ctrl = _webController;
    if (ctrl == null || _capturedStream || _useWebFallback) return;
    try {
      final res = await ctrl.evaluateJavascript(
        source:
            "(function(){var v=document.querySelector('video');var u=window.__mrdbFoundMediaUrl||(v?(v.currentSrc||v.src):'')||'';var r=!!(window.__mrdbMediaReady||(v&&v.readyState>=1));return u?JSON.stringify({u:u,r:r}):'';})();",
      );
      final raw = res?.toString().trim() ?? '';
      if (raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final candidate = (decoded['u'] ?? '').toString().trim();
        final ready = decoded['r'] == true;
        if (candidate.isNotEmpty) {
          await _handlePotentialStreamUrl(candidate, forceAcceptHttpVideo: ready);
        }
      }
    } catch (_) {}
  }

  Future<void> _handlePotentialStreamUrl(
    String rawUrl, {
    Map<String, String>? headers,
    bool forceAcceptHttpVideo = false,
  }) async {
    if (_capturedStream || _useWebFallback || _launchingNative || !mounted) {
      return;
    }
    final isPlayable = VidspeedPlayerPage.isPlayableStreamUrl(rawUrl) ||
        (forceAcceptHttpVideo &&
            (rawUrl.startsWith('http://') || rawUrl.startsWith('https://')));
    if (!isPlayable) return;

    _capturedStream = true;
    _launchingNative = true;
    _cancelResolveTimers();

    if (mounted) {
      setState(() {
        _resolverStatus = 'Launching MRDb Player...';
      });
    }

    try {
      await _webController?.evaluateJavascript(
        source:
            "document.querySelectorAll('video,audio').forEach(function(m){try{m.pause();m.src='';}catch(_){}});",
      );
      await _webController?.loadUrl(
        urlRequest: URLRequest(url: WebUri('about:blank')),
      );
    } catch (_) {}

    if (mounted) {
      setState(() => _webviewActive = false);
    }

    Duration? resumeAt;
    try {
      final progressMap =
          await TelegramStreamService.instance.getAllWatchProgress();
      final saved = progressMap[_progressKey];
      if (saved != null && saved.canResume) {
        resumeAt = Duration(milliseconds: saved.positionMs);
      }
    } catch (_) {}

    if (!mounted) return;

    final lowerUrl = rawUrl.toLowerCase();
    final isHls =
        lowerUrl.contains('.m3u8') || lowerUrl.contains('cno-proxy.php');
    final fallbackRef = _overrideEmbedUrl != null
        ? (Uri.tryParse(_overrideEmbedUrl!)?.origin ?? 'https://ww1.vidspeed.sbs')
        : 'https://ww1.vidspeed.sbs';
    final cleanHeaders = VidspeedPlayerPage.sanitizeStreamHeaders(
      headers,
      fallbackReferer: '$fallbackRef/',
    );

    var requestedWebFallback = false;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (playerCtx) => MkvStreamPlayerPage(
          title: _displayTitle,
          streamUrl: rawUrl,
          httpHeaders: cleanHeaders,
          bypassLocalProxy: true,
          allowDownload: !isHls,
          formatLabel: isHls ? 'HLS' : 'HD',
          progressKey: _progressKey,
          initialPosition: resumeAt,
          thumbnailUrl: widget.thumbnailUrl,
          fallbackWebUrl: _currentUrl,
          isOwner: widget.isOwner,
          preferredAudioLangCode: _preferredAudioLangCode,
          preferredAudioLangName: _preferredAudioLangName,
          onOpenWebFallback: () {
            requestedWebFallback = true;
            Navigator.pop(playerCtx);
          },
        ),
      ),
    );

    if (!mounted) return;
    if (requestedWebFallback) {
      _switchToWebFallback(reload: true);
    } else {
      Navigator.pop(context);
    }
  }

  URLRequest _buildInitialRequest() {
    return URLRequest(
      url: WebUri(_currentUrl),
      headers: _overrideEmbedUrl != null
          ? const {'Referer': 'https://ww1.vidspeed.sbs/'}
          : null,
    );
  }

  void _switchToWebFallback({bool reload = false}) {
    _cancelResolveTimers();
    if (!mounted) return;
    setState(() {
      _useWebFallback = true;
      _capturedStream = false;
      _launchingNative = false;
      _webviewActive = true;
      if (reload) {
        _isLoading = true;
        _loadError = null;
      }
    });
    if (reload) {
      _webController?.loadUrl(
        urlRequest: _buildInitialRequest(),
      );
    }
  }

  Future<void> _setLandscapeMode(bool landscape) async {
    _isLandscape = landscape;
    if (landscape) {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      await _restorePortraitSystemUi();
    }
    if (mounted) setState(() {});
  }

  Future<void> _restorePortraitSystemUi() async {
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  void _switchEpisode(int newEpisode) {
    if (newEpisode < 1) return;
    if (widget.maxEpisodesInSeason != null &&
        newEpisode > widget.maxEpisodesInSeason!) {
      return;
    }
    setState(() {
      _episode = newEpisode;
      _loadError = null;
      _isLoading = true;
      _progress = 0;
    });
    widget.onEpisodeChanged?.call(_season, _episode);
    _webController?.loadUrl(
      urlRequest: URLRequest(url: WebUri(_currentUrl)),
    );
  }

  bool _isAllowedNavigation(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'about' || scheme == 'blob' || scheme == 'data') {
      return true;
    }
    if (scheme != 'https' && scheme != 'http') {
      return false;
    }
    final host = uri.host.toLowerCase();
    // Keep the main frame on vidspeed.sbs (and its subdomains) or the chosen
    // audio server's host to stop ad hijacks.
    if (host == 'vidspeed.sbs' || host.endsWith('.vidspeed.sbs')) {
      return true;
    }
    if (_overrideEmbedUrl != null) {
      final overrideHost =
          Uri.tryParse(_overrideEmbedUrl!)?.host.toLowerCase() ?? '';
      if (overrideHost.isNotEmpty &&
          (host == overrideHost || host.endsWith('.$overrideHost'))) {
        return true;
      }
    }
    return false;
  }

  Future<void> _reloadPage() async {
    setState(() {
      _loadError = null;
      _isLoading = true;
    });
    await _webController?.loadUrl(
      urlRequest: _buildInitialRequest(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canGoPrev = widget.isTvSeries && _episode > 1;
    final canGoNext =
        widget.isTvSeries &&
        (widget.maxEpisodesInSeason == null ||
            _episode < widget.maxEpisodesInSeason!);

    return PopScope(
      canPop: !_isLandscape,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _isLandscape) {
          _setLandscapeMode(false);
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          top: !_isWebFullscreen && !_isLandscape,
          bottom: !_isWebFullscreen && !_isLandscape,
          child: Column(
            children: [
              if (!_isWebFullscreen && _useWebFallback)
                Container(
                  color: _kBg,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: 'Back',
                        onPressed: () async {
                          if (_isLandscape) {
                            await _setLandscapeMode(false);
                          }
                          if (context.mounted) Navigator.pop(context);
                        },
                        icon: const Icon(
                          Icons.arrow_back_ios_new_rounded,
                          color: Colors.white,
                          size: 19,
                        ),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              widget.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Row(
                              children: [
                                Container(
                                  width: 6,
                                  height: 6,
                                  decoration: const BoxDecoration(
                                    color: _kAccent,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  widget.isTvSeries
                                      ? 'S$_season • E$_episode  •  VidSpeed'
                                      : 'VidSpeed Stream',
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.65),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (_blockedPopups > 0) ...[
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: _kAccent.withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      '$_blockedPopups ads blocked',
                                      style: const TextStyle(
                                        color: _kAccent,
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (widget.isTvSeries) ...[
                        IconButton(
                          tooltip: 'Previous Episode',
                          onPressed: canGoPrev
                              ? () => _switchEpisode(_episode - 1)
                              : null,
                          icon: Icon(
                            Icons.skip_previous_rounded,
                            color: canGoPrev ? Colors.white : Colors.white24,
                            size: 22,
                          ),
                        ),
                        IconButton(
                          tooltip: 'Next Episode',
                          onPressed: canGoNext
                              ? () => _switchEpisode(_episode + 1)
                              : null,
                          icon: Icon(
                            Icons.skip_next_rounded,
                            color: canGoNext ? _kAccent : Colors.white24,
                            size: 22,
                          ),
                        ),
                      ],
                      IconButton(
                        tooltip: 'Reload',
                        onPressed: _reloadPage,
                        icon: const Icon(
                          Icons.refresh_rounded,
                          color: Colors.white70,
                          size: 20,
                        ),
                      ),
                      IconButton(
                        tooltip: _isLandscape
                            ? 'Exit Landscape'
                            : 'Landscape Mode',
                        onPressed: () => _setLandscapeMode(!_isLandscape),
                        icon: Icon(
                          _isLandscape
                              ? Icons.fullscreen_exit_rounded
                              : Icons.screen_rotation_rounded,
                          color: Colors.white70,
                          size: 20,
                        ),
                      ),
                    ],
                  ),
                ),
              if (_useWebFallback && _isLoading && _loadError == null)
                LinearProgressIndicator(
                  value: _progress > 0 && _progress < 1 ? _progress : null,
                  minHeight: 2.5,
                  backgroundColor: Colors.white10,
                  valueColor: const AlwaysStoppedAnimation<Color>(_kAccent),
                ),
              Expanded(
                child: Stack(
                  children: [
                    if (_webviewActive)
                      InAppWebView(
                        initialUrlRequest: _buildInitialRequest(),
                        initialUserScripts: UnmodifiableListView<UserScript>([
                          UserScript(
                            source: VidspeedPlayerPage._autoPlayAndProbeScript,
                            injectionTime:
                                UserScriptInjectionTime.AT_DOCUMENT_END,
                            forMainFrameOnly: false,
                          ),
                        ]),
                        initialSettings: InAppWebViewSettings(
                          javaScriptEnabled: true,
                          mediaPlaybackRequiresUserGesture: false,
                          allowsInlineMediaPlayback: true,
                          useHybridComposition: true,
                          useShouldInterceptRequest: true,
                          useOnLoadResource: true,
                          javaScriptCanOpenWindowsAutomatically: false,
                          supportMultipleWindows: true,
                          builtInZoomControls: false,
                          displayZoomControls: false,
                          transparentBackground: true,
                          mixedContentMode:
                              MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
                        ),
                        onWebViewCreated: (controller) {
                          _webController = controller;
                        },
                        onProgressChanged: (_, progress) {
                          if (!mounted) return;
                          setState(() {
                            _progress = progress / 100.0;
                            if (progress >= 100) {
                              _isLoading = false;
                            }
                          });
                        },
                        onLoadStart: (_, _) {
                          if (!mounted) return;
                          setState(() {
                            _isLoading = true;
                            _loadError = null;
                          });
                        },
                        onLoadStop: (_, _) {
                          if (!mounted) return;
                          setState(() {
                            _isLoading = false;
                            if (!_useWebFallback && !_capturedStream) {
                              _resolverStatus = 'Looking for video source...';
                            }
                          });
                        },
                        shouldInterceptRequest: (_, request) async {
                          unawaited(
                            _handlePotentialStreamUrl(
                              request.url.toString(),
                              headers: request.headers,
                            ),
                          );
                          return null;
                        },
                        onLoadResource: (_, resource) {
                          unawaited(
                            _handlePotentialStreamUrl(resource.url.toString()),
                          );
                        },
                        onReceivedError: (_, request, error) {
                          if (request.isForMainFrame != true) return;
                          if (!mounted) return;
                          _cancelResolveTimers();
                          setState(() {
                            _isLoading = false;
                            _useWebFallback = true;
                            _loadError = error.description.isNotEmpty
                                ? error.description
                                : 'Failed to load stream player.';
                          });
                        },
                        onCreateWindow: (_, _) async {
                          if (mounted) {
                            setState(() => _blockedPopups++);
                          }
                          return false;
                        },
                        shouldOverrideUrlLoading: (_, navigationAction) async {
                          final uri = navigationAction.request.url;
                          if (uri == null) return NavigationActionPolicy.ALLOW;
                          if (navigationAction.isForMainFrame &&
                              !_isAllowedNavigation(uri)) {
                            if (mounted) {
                              setState(() => _blockedPopups++);
                            }
                            return NavigationActionPolicy.CANCEL;
                          }
                          return NavigationActionPolicy.ALLOW;
                        },
                        onEnterFullscreen: (_) {
                          setState(() => _isWebFullscreen = true);
                          _setLandscapeMode(true);
                        },
                        onExitFullscreen: (_) {
                          setState(() => _isWebFullscreen = false);
                          _setLandscapeMode(false);
                        },
                      ),
                    if (!_useWebFallback)
                      Positioned.fill(
                        child: Container(
                          color: _kBg,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (widget.thumbnailUrl != null &&
                                  widget.thumbnailUrl!.isNotEmpty)
                                Opacity(
                                  opacity: 0.25,
                                  child: Image.network(
                                    widget.thumbnailUrl!,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) =>
                                        const SizedBox.shrink(),
                                  ),
                                ),
                              Center(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 28,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const CircularProgressIndicator(
                                        color: _kAccent,
                                        strokeWidth: 3,
                                      ),
                                      const SizedBox(height: 18),
                                      Text(
                                        _displayTitle,
                                        textAlign: TextAlign.center,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 16,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        _resolverStatus,
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          color: Colors.white.withValues(
                                            alpha: 0.72,
                                          ),
                                          fontSize: 13,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                      const SizedBox(height: 22),
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          OutlinedButton(
                                            onPressed: () {
                                              _cancelResolveTimers();
                                              Navigator.pop(context);
                                            },
                                            style: OutlinedButton.styleFrom(
                                              foregroundColor: Colors.white70,
                                              side: const BorderSide(
                                                color: Colors.white24,
                                              ),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                              ),
                                            ),
                                            child: const Text('Cancel'),
                                          ),
                                          const SizedBox(width: 10),
                                          TextButton.icon(
                                            onPressed: _switchToWebFallback,
                                            style: TextButton.styleFrom(
                                              foregroundColor: _kAccent,
                                            ),
                                            icon: const Icon(
                                              Icons.public_rounded,
                                              size: 17,
                                            ),
                                            label: const Text(
                                              'Use Web Player',
                                              style: TextStyle(
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (_loadError != null && _useWebFallback)
                      Container(
                        color: _kBg,
                        alignment: Alignment.center,
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.wifi_off_rounded,
                              color: Colors.white54,
                              size: 44,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              _loadError!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 13.5,
                              ),
                            ),
                            const SizedBox(height: 16),
                            ElevatedButton.icon(
                              onPressed: _reloadPage,
                              style: ElevatedButton.styleFrom(
                                backgroundColor: _kAccent,
                                foregroundColor: Colors.black,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text(
                                'Retry Stream',
                                style: TextStyle(fontWeight: FontWeight.w800),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
