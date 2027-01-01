import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:mrdb/services/app_update_service.dart';
import 'package:mrdb/services/movie_download_service.dart';
import 'package:mrdb/services/network_service.dart';
import 'package:mrdb/services/stream_proxy_service.dart';
import 'package:mrdb/services/telegram_auth_service.dart';
import 'package:mrdb/services/telegram_stream_service.dart';
import 'package:mrdb/services/video_frame_thumbnail_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

/// Alternate audio/dub stream option presented inside [MkvStreamPlayerPage]'s
/// Audio Track bottom sheet (e.g. Multi Language, Hindi Dub, English Dub).
class StreamAudioSourceOption {
  final String id;
  final String label;
  final String? url;
  final String? preferredLangCode;
  final String? preferredLangName;

  const StreamAudioSourceOption({
    required this.id,
    required this.label,
    this.url,
    this.preferredLangCode,
    this.preferredLangName,
  });
}

/// Fullscreen landscape `.mkv` / `.mp4` streaming player powered by `media_kit`
/// (`libmpv`), supporting HTTP byte-range seeking, multi-audio tracks, and
/// embedded subtitles.
class MkvStreamPlayerPage extends StatefulWidget {
  final String title;
  final String streamUrl;
  final String? fallbackWebUrl;
  final String? formatLabel;
  final String? progressKey;
  final Duration? initialPosition;
  final String? thumbnailUrl;
  final String? thumbnailPath;
  final List<int> disabledAudioIndices;
  final bool? isOwner;
  final Map<String, String>? httpHeaders;
  final bool bypassLocalProxy;
  final bool allowDownload;
  final VoidCallback? onOpenWebFallback;
  final String? preferredAudioLangCode;
  final String? preferredAudioLangName;

  const MkvStreamPlayerPage({
    super.key,
    required this.title,
    required this.streamUrl,
    this.fallbackWebUrl,
    this.formatLabel,
    this.progressKey,
    this.initialPosition,
    this.thumbnailUrl,
    this.thumbnailPath,
    this.disabledAudioIndices = const [],
    this.isOwner,
    this.httpHeaders,
    this.bypassLocalProxy = false,
    this.allowDownload = true,
    this.onOpenWebFallback,
    this.preferredAudioLangCode,
    this.preferredAudioLangName,
  });

  @override
  State<MkvStreamPlayerPage> createState() => _MkvStreamPlayerPageState();
}

class _MkvStreamPlayerPageState extends State<MkvStreamPlayerPage> {
  static const Color _kAccent = Color(0xFFF5B800);

  Player? _player;
  VideoController? _videoController;

  bool _showControls = true;
  bool _isSeekingSlider = false;
  double _sliderValueMs = 0;
  bool _showForwardIndicator = false;
  bool _showRewindIndicator = false;
  bool _showCenterPlayPauseIndicator = false;
  bool _centerIndicatorPlaying = false;
  bool _isLongPressSpeed = false;
  double _rateBeforeLongPress = 1.0;
  BoxFit _videoFit = BoxFit.contain;
  int? _selectedScaleHeight;
  String? _errorMessage;

  static const MethodChannel _controlsChannel = MethodChannel(
    'com.mrdb.flit/player_controls',
  );
  static const EventChannel _networkChannel = EventChannel(
    'com.mrdb.flit/player_network',
  );
  final StreamProxyService _streamProxy = StreamProxyService();
  int _seekGeneration = 0;
  bool _wasOffline = false;
  bool _recoveringConnection = false;
  String _lastTransport = '';
  Duration _lastKnownPosition = Duration.zero;
  Duration _bufferedPosition = Duration.zero;
  Duration _streamBaseOffset = Duration.zero;
  Duration _knownDuration = Duration.zero;
  int? _activeTranscodeHeight;
  int? _originalHeight;
  bool? _serverTranscodeSupported;
  bool _autoAbrMode = true;
  bool _dataSaverMode = true;
  int _slowAbrTicks = 0;
  int _fastRecoveryTicks = 0;
  bool _slowNetworkCushionActive = false;
  bool _isBufferGuardActive = false;
  DateTime? _bufferGuardStartedAt;
  Timer? _bufferGuardTimer;
  bool _userPausedPlayback = false;
  bool _isHorizontalSeeking = false;
  double _horizontalDragStartX = 0;
  Duration _horizontalSeekStartPos = Duration.zero;
  Duration _horizontalSeekTarget = Duration.zero;
  final List<DateTime> _rebufferTimestamps = <DateTime>[];
  DateTime _lastAbrSwitchAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _stallStartedAt;
  Timer? _stallWatchdogTimer;
  Timer? _abrTimer;
  StreamSubscription<dynamic>? _networkSub;

  double _brightness = 0.5;
  double _volume = 1.0;
  String? _activeDragType; // 'brightness' or 'volume'
  double _dragStartValue = 0.5;
  double _dragStartY = 0;
  bool _didInitialFrameCapture = false;
  bool _capturingFrame = false;
  bool _didExitCapture = false;
  bool _appliedInitialAudioFilter = false;
  bool _appliedInitialPreferredAudio = false;
  bool _hasSurfaceFrame = false;
  bool _applied4kSwTuning = false;
  bool _hasFirstFrame = false;
  bool _awaitingInitialResumeSeek = false;
  String? _resolvedThumbPath;
  DateTime _lastProgressSave = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastDataUsageSave = DateTime.fromMillisecondsSinceEpoch(0);

  bool _isOwner = false;
  bool _pinDataOverlay = true;
  int _priorSavedVideoBytes = 0;
  int _completedProxyBytes = 0;
  int _lastProxyBytes = 0;
  int _completedCacheSavedBytes = 0;
  int _lastCacheSavedBytes = 0;
  int _sessionResetBaselineBytes = 0;
  int _cacheResetBaselineBytes = 0;

  static const String _kOwnerUsagePrefsKey = 'owner_video_data_usage_v1';
  static const String _kOwnerPinMeterKey = 'owner_player_pin_data_meter';

  String get _effectiveProgressKey {
    final pk = widget.progressKey?.trim() ?? '';
    if (pk.isNotEmpty) return pk;
    return widget.streamUrl.trim();
  }

  bool get _isRemoteStreamUrl {
    final lower = widget.streamUrl.trim().toLowerCase();
    return lower.startsWith('http://') || lower.startsWith('https://');
  }

  static bool _isHlsStreamUrl(String url) {
    final lower = url.trim().toLowerCase();
    return lower.contains('.m3u8') || lower.contains('cno-proxy.php');
  }

  bool get _shouldBypassLocalProxy =>
      widget.bypassLocalProxy ||
      (widget.httpHeaders?.isNotEmpty ?? false) ||
      _isHlsStreamUrl(widget.streamUrl);

  bool get _useLocalProxy => _isRemoteStreamUrl && !_shouldBypassLocalProxy;

  static final RegExp _trailingExtRegex = RegExp(
    r'\.(mkv|mp4|avi|mov|webm|m4v|ts|flv)$',
    caseSensitive: false,
  );

  String _cleanTitle(String raw) => raw.replaceFirst(_trailingExtRegex, '').trim();

  Timer? _hideTimer;
  Timer? _indicatorTimer;
  Timer? _centerIndicatorTimer;
  Timer? _dragHideTimer;
  final List<StreamSubscription<dynamic>> _subs = [];

  @override
  void initState() {
    super.initState();
    _isOwner = widget.isOwner ?? false;
    _dataSaverMode = _useLocalProxy;
    _autoAbrMode = false;
    _selectedScaleHeight = _useLocalProxy ? 480 : null;
    _lastKnownPosition = widget.initialPosition ?? Duration.zero;
    _sliderValueMs = _lastKnownPosition.inMilliseconds.toDouble();
    _awaitingInitialResumeSeek = _lastKnownPosition > Duration.zero;
    _streamProxy.stats.addListener(_onProxyStatsChanged);
    _initOwnerDataUsage();
    _initLocalThumbnail();
    NetworkService.instance.enterPlayerExclusiveMode();
    VideoFrameThumbnailService.instance.setPaused(true);
    AppUpdateService.instance.pauseBackgroundWorkForPlayback();
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _loadDeviceLevels();
    _initPlayerPerformanceAndNetwork();
    _startStallWatchdog();
    if (_useLocalProxy) {
      _startAbrMonitor();
    }
    _initAndOpen();
  }

  String get _usageVideoKey {
    final pk = widget.progressKey?.trim() ?? '';
    if (pk.isNotEmpty) return pk;
    final cleanUrl = widget.streamUrl.trim();
    if (cleanUrl.isNotEmpty) {
      return MovieDownloadService.canonicalIdForUrl(cleanUrl);
    }
    return widget.title.trim();
  }

  int get _rawSessionDownloadedBytes =>
      _completedProxyBytes + _lastProxyBytes;

  int get _displaySessionDownloadedBytes =>
      math.max(0, _rawSessionDownloadedBytes - _sessionResetBaselineBytes);

  int get _displayTotalVideoBytes =>
      _priorSavedVideoBytes + _displaySessionDownloadedBytes;

  int get _displayCacheSavedBytes => math.max(
        0,
        (_completedCacheSavedBytes + _lastCacheSavedBytes) -
            _cacheResetBaselineBytes,
      );

  Future<void> _initOwnerDataUsage() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final ownerFlag = widget.isOwner ?? TelegramAuthService.instance.isOwner;
      final pinMeter = prefs.getBool(_kOwnerPinMeterKey) ?? true;
      int savedBytes = 0;
      final rawMap = prefs.getString(_kOwnerUsagePrefsKey);
      if (rawMap != null && rawMap.isNotEmpty) {
        final decoded = jsonDecode(rawMap);
        if (decoded is Map) {
          final entry = decoded[_usageVideoKey];
          if (entry is Map) {
            savedBytes = (entry['bytes'] as num?)?.toInt() ?? 0;
          } else if (entry is num) {
            savedBytes = entry.toInt();
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _isOwner = ownerFlag;
        _pinDataOverlay = pinMeter;
        _priorSavedVideoBytes = math.max(0, savedBytes);
      });
    } catch (_) {}
  }

  void _onProxyStatsChanged() {
    final net = _streamProxy.stats.value;
    if (net.downloadedBytes < _lastProxyBytes) {
      _completedProxyBytes += _lastProxyBytes;
    }
    _lastProxyBytes = net.downloadedBytes;

    if (net.cacheServedBytes < _lastCacheSavedBytes) {
      _completedCacheSavedBytes += _lastCacheSavedBytes;
    }
    _lastCacheSavedBytes = net.cacheServedBytes;

    if (_isOwner &&
        _isRemoteStreamUrl &&
        DateTime.now().difference(_lastDataUsageSave).inSeconds >= 10) {
      _lastDataUsageSave = DateTime.now();
      unawaited(_saveOwnerDataUsageNow());
    }
  }

  Future<void> _saveOwnerDataUsageNow() async {
    if (!_isOwner) return;
    final total = _displayTotalVideoBytes;
    if (total <= 0) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kOwnerUsagePrefsKey);
      final map = <String, dynamic>{};
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            map[k.toString()] = v;
          });
        }
      }
      map[_usageVideoKey] = {
        'bytes': total,
        'title': _cleanTitle(widget.title),
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      };
      if (map.length > 200) {
        final entries = map.entries.toList()
          ..sort((a, b) {
            final ta = (a.value is Map)
                ? ((a.value['updatedAt'] as num?)?.toInt() ?? 0)
                : 0;
            final tb = (b.value is Map)
                ? ((b.value['updatedAt'] as num?)?.toInt() ?? 0)
                : 0;
            return tb.compareTo(ta);
          });
        map
          ..clear()
          ..addEntries(entries.take(200));
      }
      await prefs.setString(_kOwnerUsagePrefsKey, jsonEncode(map));
    } catch (_) {}
  }

  Future<void> _resetOwnerDataUsageForVideo() async {
    setState(() {
      _priorSavedVideoBytes = 0;
      _sessionResetBaselineBytes = _rawSessionDownloadedBytes;
      _cacheResetBaselineBytes =
          _completedCacheSavedBytes + _lastCacheSavedBytes;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kOwnerUsagePrefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.remove(_usageVideoKey);
          await prefs.setString(_kOwnerUsagePrefsKey, jsonEncode(decoded));
        }
      }
    } catch (_) {}
  }

  void _initLocalThumbnail() {
    final direct = widget.thumbnailPath?.trim();
    if (direct != null && direct.isNotEmpty && File(direct).existsSync()) {
      _resolvedThumbPath = direct;
      return;
    }
    final cached = VideoFrameThumbnailService.instance.pathFor(
      _effectiveProgressKey,
    );
    if (cached != null && cached.isNotEmpty && File(cached).existsSync()) {
      _resolvedThumbPath = cached;
      return;
    }
    unawaited(_resolveSavedThumbnail());
  }

  Future<void> _resolveSavedThumbnail() async {
    final frames = await TelegramStreamService.instance.getAllCapturedFrames();
    final path = frames[_effectiveProgressKey];
    if (!mounted || _hasFirstFrame) return;
    if (path != null && path.isNotEmpty && File(path).existsSync()) {
      setState(() => _resolvedThumbPath = path);
    }
  }

  void _startAbrMonitor() {
    _abrTimer?.cancel();
    _abrTimer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (!mounted || !_autoAbrMode || !_hasFirstFrame || !_isRemoteStreamUrl) {
        return;
      }
      final p = _player;
      if (p == null) return;
      final net = _streamProxy.stats.value;
      if (net.phase == StreamConnectionPhase.offline) return;

      final isMobile = _isMobileTransport(_lastTransport);
      if (isMobile && !_dataSaverMode && _selectedScaleHeight == null) {
        unawaited(_applyQualitySelection(val: -1, fromUser: false));
        return;
      }

      final now = DateTime.now();
      if (now.difference(_lastAbrSwitchAt).inSeconds < 18) return;

      final speed = net.bytesPerSecond;
      final isBuffering = p.state.buffering;
      if (isBuffering || (speed > 0 && speed < 550 * 1024)) {
        _fastRecoveryTicks = 0;
        _slowAbrTicks++;
        if (isBuffering && !_slowNetworkCushionActive) {
          unawaited(_setSlowNetworkCushion(true));
        }
        if (_slowAbrTicks >= (isBuffering ? 1 : 2)) {
          _slowAbrTicks = 0;
          final currentH = _activeTranscodeHeight ??
              _selectedScaleHeight ??
              _originalHeight ??
              1080;
          int? stepDown;
          if (currentH > 720) {
            stepDown = 720;
          } else if (currentH > 480) {
            stepDown = 480;
          } else if (currentH > 360) {
            stepDown = 360;
          }
          if (stepDown != null && stepDown != _selectedScaleHeight) {
            _lastAbrSwitchAt = now;
            unawaited(
              _applyQualitySelection(
                val: stepDown,
                fromUser: false,
                keepAutoAbr: true,
              ),
            );
          }
        }
      } else {
        _slowAbrTicks = 0;
        if (_slowNetworkCushionActive && speed >= 1.8 * 1024 * 1024) {
          _fastRecoveryTicks++;
          if (_fastRecoveryTicks >= 2) {
            _fastRecoveryTicks = 0;
            unawaited(_setSlowNetworkCushion(false));
          }
        } else {
          _fastRecoveryTicks = 0;
        }
        if (!isMobile &&
            !_dataSaverMode &&
            speed >= 3.0 * 1024 * 1024 &&
            _selectedScaleHeight != null) {
          final currentH = _selectedScaleHeight!;
          int nextVal = 0;
          if (currentH < 480) {
            nextVal = 480;
          } else if (currentH < 720 && (_originalHeight ?? 1080) > 720) {
            nextVal = 720;
          }
          _lastAbrSwitchAt = now;
          unawaited(
            _applyQualitySelection(
              val: nextVal,
              fromUser: false,
              keepAutoAbr: true,
            ),
          );
        }
      }
    });
  }

  bool _isMobileTransport(String transportLabel) {
    final lower = transportLabel.toLowerCase();
    return lower.contains('mobile') ||
        lower.contains('cell') ||
        lower.contains('4g') ||
        lower.contains('5g') ||
        lower.contains('3g');
  }

  void _startStallWatchdog() {
    _stallWatchdogTimer?.cancel();
    _stallWatchdogTimer = Timer.periodic(const Duration(seconds: 6), (_) {
      if (!mounted) return;
      final p = _player;
      final buffering = p?.state.buffering ?? false;
      final net = _streamProxy.stats.value;
      final hasBufferedAhead =
          _bufferedPosition > _effectivePosition + const Duration(seconds: 1);
      if (!buffering ||
          hasBufferedAhead ||
          net.phase == StreamConnectionPhase.offline ||
          net.phase == StreamConnectionPhase.retrying) {
        _stallStartedAt = null;
        return;
      }
      if (net.bytesPerSecond >= 16 * 1024) {
        _stallStartedAt = null;
        return;
      }
      _stallStartedAt ??= DateTime.now();
      if (DateTime.now().difference(_stallStartedAt!).inSeconds >= 22 &&
          !_recoveringConnection) {
        _stallStartedAt = null;
        unawaited(_recoverStreamConnection());
      }
    });
  }

  Future<void> _initPlayerPerformanceAndNetwork() async {
    try {
      final transport = await _controlsChannel.invokeMethod<String>(
        'setPlayerPerformanceMode',
        {'enabled': true},
      );
      if (transport != null && transport.trim().isNotEmpty) {
        _lastTransport = transport.trim();
        _wasOffline = _lastTransport.toLowerCase() == 'offline';
        _streamProxy.setTransportLabel(_lastTransport);
        if (_isRemoteStreamUrl &&
            _autoAbrMode &&
            !_dataSaverMode &&
            _selectedScaleHeight == null &&
            _isMobileTransport(_lastTransport)) {
          _dataSaverMode = true;
          unawaited(
            _applyQualitySelection(val: -1, fromUser: false, keepAutoAbr: true),
          );
        }
      }
    } catch (_) {
      // Ignore on unsupported platforms or test environments.
    }

    try {
      _networkSub = _networkChannel.receiveBroadcastStream().listen((event) {
        if (!mounted || event == null) return;
        final label = event.toString().trim();
        if (label.isEmpty) return;
        final isOffline = label.toLowerCase() == 'offline';
        final networkRestored = _wasOffline && !isOffline;
        final networkSwitched =
            !isOffline && _lastTransport.isNotEmpty && _lastTransport != label;
        _wasOffline = isOffline;
        _lastTransport = label;
        _streamProxy.setTransportLabel(label);

        if ((networkRestored || networkSwitched) &&
            (_errorMessage != null || (_player?.state.buffering ?? false))) {
          unawaited(_recoverStreamConnection());
        }
      }, onError: (_) {});
    } catch (_) {
      // Ignore if event channel is unavailable in tests.
    }
  }

  Future<void> _recoverStreamConnection() async {
    if (!mounted || _recoveringConnection) return;
    _recoveringConnection = true;
    try {
      await _initAndOpen();
    } finally {
      _recoveringConnection = false;
    }
  }

  String? _buildTranscodeUrl(int height, int startSeconds) {
    if (!_useLocalProxy) return null;
    final uri = Uri.tryParse(widget.streamUrl.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    int? msgId;
    String? hash = uri.queryParameters['hash']?.trim();
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.length >= 2) {
      msgId = int.tryParse(segments[0]);
    } else if (segments.length == 1) {
      final m = RegExp(r'^([a-zA-Z0-9_-]{6})(\d+)$').firstMatch(segments[0]);
      if (m != null) {
        hash = m.group(1);
        msgId = int.tryParse(m.group(2)!);
      }
    }
    if (msgId == null || hash == null || hash.isEmpty) return null;
    final portPart = uri.hasPort ? ':${uri.port}' : '';
    final sec = math.max(0, startSeconds);
    return '${uri.scheme}://${uri.host}$portPart/transcode/$msgId/${height}p?hash=${Uri.encodeQueryComponent(hash)}&ss=$sec';
  }

  Future<void> _loadDeviceLevels() async {
    try {
      final b = await _controlsChannel.invokeMethod<double>('getBrightness');
      final v = await _controlsChannel.invokeMethod<double>('getVolume');
      if (mounted) {
        setState(() {
          if (b != null) _brightness = b.clamp(0.01, 1.0);
          if (v != null) _volume = v.clamp(0.0, 1.0);
        });
      }
    } catch (_) {
      // Ignore on unsupported platforms or test environments.
    }
  }

  Future<void> _initAndOpen() async {
    setState(() {
      _errorMessage = null;
      _hasSurfaceFrame = false;
      _hasFirstFrame = false;
      _applied4kSwTuning = false;
    });
    try {
      MediaKit.ensureInitialized();
      if (_player == null) {
        final p = Player(
          configuration: PlayerConfiguration(
            bufferSize: 32 * 1024 * 1024,
            logLevel: kDebugMode ? MPVLogLevel.warn : MPVLogLevel.error,
          ),
        );
        final vc = VideoController(
          p,
          configuration: const VideoControllerConfiguration(
            enableHardwareAcceleration: true,
            hwdec: 'mediacodec,mediacodec-copy,auto-safe',
          ),
        );
        _player = p;
        _videoController = vc;
        // Wait for VideoController platform init so AndroidVideoController.create
        // does not overwrite hwdec back to 'auto-safe'.
        try {
          await vc.platform.future.timeout(const Duration(seconds: 3));
        } catch (_) {}
        if (kDebugMode) {
          _subs.add(
            p.stream.log.listen((entry) {
              debugPrint('[mpv ${entry.level}] ${entry.prefix}: ${entry.text}');
            }),
          );
        }
        vc.waitUntilFirstFrameRendered.then((_) {
          if (!mounted) return;
          _hasSurfaceFrame = true;
          if (!p.state.buffering && p.state.position > Duration.zero) {
            setState(() => _hasFirstFrame = true);
          }
        });

        _subs.add(
          p.stream.error.listen((msg) {
            if (!mounted || msg.trim().isEmpty) return;
            // Ignore transient/non-fatal mpv warnings while video is playing
            if (p.state.playing) return;
            if (_activeTranscodeHeight != null && !_recoveringConnection) {
              _serverTranscodeSupported = false;
              _activeTranscodeHeight = null;
              _streamBaseOffset = Duration.zero;
              unawaited(_recoverStreamConnection());
              return;
            }
            setState(() {
              _errorMessage = msg;
              _showControls = true;
            });
          }),
        );
        _subs.add(
          p.stream.playing.listen((playing) {
            if (!mounted) return;
            setState(() {
              if (playing) {
                _errorMessage = null;
              }
            });
            if (playing) {
              _scheduleHideControls();
            } else {
              _hideTimer?.cancel();
              if (_hasSurfaceFrame &&
                  _effectivePosition >= const Duration(seconds: 3)) {
                unawaited(_captureFrameNow(asLastFrame: true));
              }
            }
          }),
        );
        _subs.add(
          p.stream.position.listen((rawPos) {
            if (!mounted || _isSeekingSlider) return;
            final effectivePos = _streamBaseOffset + rawPos;
            if (_awaitingInitialResumeSeek) {
              final targetFloor = _lastKnownPosition > const Duration(seconds: 3)
                  ? _lastKnownPosition - const Duration(seconds: 3)
                  : Duration.zero;
              final reachedResume = effectivePos >= targetFloor;
              final startedElsewhere =
                  !p.state.buffering && _hasSurfaceFrame && rawPos > Duration.zero;
              if (!reachedResume && !startedElsewhere) {
                return;
              }
              _awaitingInitialResumeSeek = false;
            }
            if (effectivePos > Duration.zero) {
              _lastKnownPosition = effectivePos;
            }
            final shouldRevealFirstFrame =
                !_hasFirstFrame &&
                _hasSurfaceFrame &&
                !p.state.buffering &&
                rawPos > Duration.zero;
            setState(() {
              _sliderValueMs = effectivePos.inMilliseconds.toDouble();
              if (rawPos > Duration.zero && _errorMessage != null) {
                _errorMessage = null;
              }
              if (shouldRevealFirstFrame) {
                _hasFirstFrame = true;
              }
            });
            final now = DateTime.now();
            if (effectivePos >= const Duration(minutes: 10) &&
                !_didInitialFrameCapture) {
              _didInitialFrameCapture = true;
              unawaited(_captureFrameNow());
            }
            if (now.difference(_lastProgressSave).inSeconds >= 5) {
              _lastProgressSave = now;
              _saveProgressNow();
            }
            _evaluateBufferGuard();
          }),
        );
        _subs.add(
          p.stream.buffering.listen((buffering) {
            if (!buffering) {
              _stallStartedAt = null;
            } else if (_hasFirstFrame && !_isSeekingSlider) {
              final now = DateTime.now();
              _rebufferTimestamps.removeWhere(
                (t) => now.difference(t).inSeconds > 35,
              );
              _rebufferTimestamps.add(now);
              if (_rebufferTimestamps.length >= 2 &&
                  !_slowNetworkCushionActive) {
                unawaited(_setSlowNetworkCushion(true));
              }
            }
            if (buffering && _isLongPressSpeed) {
              unawaited(_endLongPressSpeed());
            }
            if (mounted) {
              setState(() {
                if (!buffering && _hasSurfaceFrame && p.state.position > Duration.zero) {
                  _hasFirstFrame = true;
                }
              });
            }
          }),
        );
        _subs.add(
          p.stream.playing.listen((playing) {
            if (!playing && _isLongPressSpeed) {
              unawaited(_endLongPressSpeed());
            }
          }),
        );
        _subs.add(
          p.stream.buffer.listen((rawBuf) {
            if (!mounted) return;
            setState(() => _bufferedPosition = _streamBaseOffset + rawBuf);
            _evaluateBufferGuard();
          }),
        );
        _subs.add(
          p.stream.duration.listen((rawDur) {
            if (rawDur > Duration.zero) {
              final candidate = _streamBaseOffset + rawDur;
              if (_activeTranscodeHeight == null || candidate > _knownDuration) {
                _knownDuration = candidate;
              }
            }
            if (_activeTranscodeHeight == null &&
                _originalHeight == null) {
              final trackH = p.state.track.video.h ??
                  (_selectedScaleHeight == null ? p.state.height : null);
              if (trackH != null && trackH > 0) {
                _originalHeight = trackH;
                if (trackH >= 1800) {
                  unawaited(_applyAuto4kDecodeGuard());
                }
              }
            }
            if (mounted) setState(() {});
          }),
        );
        _subs.add(
          p.stream.tracks.listen((_) {
            if (_activeTranscodeHeight == null && _originalHeight == null) {
              final h = p.state.track.video.h ??
                  (_selectedScaleHeight == null ? p.state.height : null);
              if (h != null && h > 0) {
                _originalHeight = h;
              }
            }
            if (!_appliedInitialAudioFilter &&
                widget.disabledAudioIndices.isNotEmpty) {
              final rawAudio = p.state.tracks.audio
                  .where((t) => t.id != 'auto' && t.id != 'no')
                  .toList();
              if (rawAudio.isNotEmpty) {
                final enabledTracks = <AudioTrack>[];
                for (var i = 0; i < rawAudio.length; i++) {
                  if (!widget.disabledAudioIndices.contains(i)) {
                    enabledTracks.add(rawAudio[i]);
                  }
                }
                if (enabledTracks.isNotEmpty) {
                  final activeId = p.state.track.audio.id;
                  final activeIdx = activeId == 'auto'
                      ? 0
                      : rawAudio.indexWhere((t) => t.id == activeId);
                  if (activeIdx >= 0 &&
                      widget.disabledAudioIndices.contains(activeIdx)) {
                    unawaited(p.setAudioTrack(enabledTracks.first));
                  }
                  _appliedInitialAudioFilter = true;
                }
              }
            }
            if (!_appliedInitialPreferredAudio &&
                (widget.preferredAudioLangCode != null ||
                    widget.preferredAudioLangName != null)) {
              final matched = _findMatchingAudioTrack(
                p.state.tracks.audio,
                code: widget.preferredAudioLangCode,
                name: widget.preferredAudioLangName,
              );
              if (matched != null) {
                _appliedInitialPreferredAudio = true;
                unawaited(p.setAudioTrack(matched));
              }
            }
            if (mounted) setState(() {});
          }),
        );
        _subs.add(
          p.stream.videoParams.listen((vp) {
            if (_activeTranscodeHeight == null) {
              final h = vp.dh ?? vp.h;
              if (h != null && h > 0 && _originalHeight == null) {
                if (mounted) {
                  setState(() => _originalHeight = h);
                } else {
                  _originalHeight = h;
                }
                if (h >= 1800) {
                  unawaited(_applyAuto4kDecodeGuard());
                }
              }
            }
          }),
        );
      } else {
        _videoController?.waitUntilFirstFrameRendered.then((_) {
          if (!mounted) return;
          _hasSurfaceFrame = true;
          final p = _player;
          if (p != null && !p.state.buffering && p.state.position > Duration.zero) {
            setState(() => _hasFirstFrame = true);
          }
        });
      }

      if (_player!.platform is NativePlayer) {
        final native = _player!.platform as NativePlayer;
        await _configureNativePlayerProperties(
          native,
          scaleHeight: _activeTranscodeHeight != null ? null : _selectedScaleHeight,
          forceHwCheck: false,
        );
      }

      String targetUpstreamUrl = widget.streamUrl;
      Duration? openStart = _lastKnownPosition > Duration.zero
          ? _lastKnownPosition
          : null;
      _awaitingInitialResumeSeek = openStart != null;
      if (openStart != null) {
        _sliderValueMs = openStart.inMilliseconds.toDouble();
      }

      if (_activeTranscodeHeight != null) {
        final seekSec = _lastKnownPosition.inSeconds;
        final transcoded = _buildTranscodeUrl(_activeTranscodeHeight!, seekSec);
        if (transcoded != null) {
          _streamBaseOffset = Duration(seconds: seekSec);
          targetUpstreamUrl = transcoded;
          openStart = null; // Server transcode already starts at ?ss=<seekSec>
        } else {
          _activeTranscodeHeight = null;
          _streamBaseOffset = Duration.zero;
        }
      } else {
        _streamBaseOffset = Duration.zero;
      }

      final playbackUrl = _useLocalProxy
          ? await _streamProxy.start(targetUpstreamUrl)
          : targetUpstreamUrl;
      if (!mounted) return;

      setState(() {});
      await _player!.open(
        Media(
          playbackUrl,
          httpHeaders: widget.httpHeaders,
          start: openStart,
        ),
        play: true,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage =
              'Player failed to initialize ($e). Perform a full rebuild or try Open Link.';
          _showControls = true;
        });
      }
    }
  }

  Future<void> _captureFrameNow({bool asLastFrame = false}) async {
    final p = _player;
    if (p == null || _capturingFrame || !_hasSurfaceFrame) return;
    _capturingFrame = true;
    try {
      final bytes = await p.screenshot(format: 'image/jpeg');
      if (bytes != null && bytes.isNotEmpty) {
        final key = _effectiveProgressKey;
        if (asLastFrame) {
          await TelegramStreamService.instance.saveLastFrame(key, bytes);
          if (VideoFrameThumbnailService.instance.pathFor(key) == null) {
            await TelegramStreamService.instance.saveCapturedFrame(key, bytes);
          }
        } else {
          await TelegramStreamService.instance.saveCapturedFrame(key, bytes);
        }
      }
    } catch (_) {
    } finally {
      _capturingFrame = false;
    }
  }

  Duration get _effectivePosition =>
      _streamBaseOffset + (_player?.state.position ?? Duration.zero);

  Duration get _effectiveDuration {
    final pDur = _player?.state.duration ?? Duration.zero;
    final combined = _streamBaseOffset + pDur;
    if (_activeTranscodeHeight != null && _knownDuration > combined) {
      return _knownDuration;
    }
    return combined > _knownDuration ? combined : _knownDuration;
  }

  Future<void> _saveProgressNow() async {
    final p = _player;
    if (p == null) return;
    final key = (widget.progressKey?.trim().isNotEmpty ?? false)
        ? widget.progressKey!.trim()
        : widget.streamUrl.trim();
    final pos = _lastKnownPosition > _effectivePosition
        ? _lastKnownPosition
        : _effectivePosition;
    await TelegramStreamService.instance.saveWatchProgress(
      key,
      pos,
      _effectiveDuration,
    );
  }

  @override
  void dispose() {
    final p = _player;
    if (!_didExitCapture &&
        p != null &&
        _hasSurfaceFrame &&
        _effectivePosition >= const Duration(seconds: 3)) {
      _captureFrameNow(asLastFrame: true);
    }
    _saveProgressNow();
    unawaited(_saveOwnerDataUsageNow());
    _streamProxy.stats.removeListener(_onProxyStatsChanged);
    _hideTimer?.cancel();
    _indicatorTimer?.cancel();
    _centerIndicatorTimer?.cancel();
    _dragHideTimer?.cancel();
    _stallWatchdogTimer?.cancel();
    _bufferGuardTimer?.cancel();
    _abrTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _networkSub?.cancel();
    unawaited(_streamProxy.dispose());
    _player?.dispose();
    VideoFrameThumbnailService.instance.setPaused(false);
    NetworkService.instance.exitPlayerExclusiveMode();
    _controlsChannel
        .invokeMethod<void>('setPlayerPerformanceMode', {'enabled': false})
        .then((_) {}, onError: (_) {});
    _controlsChannel
        .invokeMethod<void>('setBrightness', {'value': -1.0})
        .then((_) {}, onError: (_) {});
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  Future<void> _exitPlayer() async {
    if (!_didExitCapture) {
      _didExitCapture = true;
      final p = _player;
      if (p != null &&
          _hasSurfaceFrame &&
          _effectivePosition >= const Duration(seconds: 3)) {
        await _captureFrameNow(asLastFrame: true)
            .timeout(const Duration(milliseconds: 600), onTimeout: () {});
      }
    }
    await _saveProgressNow();
    await _saveOwnerDataUsageNow();
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    if (!mounted) return;
    Navigator.pop(context);
  }

  void _scheduleHideControls() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted &&
          (_player?.state.playing ?? false) &&
          !_isSeekingSlider) {
        setState(() => _showControls = false);
      }
    });
  }

  void _toggleControls() {
    setState(() => _showControls = !_showControls);
    if (_showControls && (_player?.state.playing ?? false)) {
      _scheduleHideControls();
    }
  }

  Future<void> _seekToEffective(Duration target) async {
    final p = _player;
    if (p == null) return;
    _awaitingInitialResumeSeek = false;
    _bufferGuardTimer?.cancel();
    _isBufferGuardActive = false;
    _bufferGuardStartedAt = null;
    _userPausedPlayback = false;
    final seekGen = ++_seekGeneration;
    var next = target;
    if (next < Duration.zero) next = Duration.zero;
    final total = _effectiveDuration;
    if (total > Duration.zero && next > total) next = total;

    final curPos = _effectivePosition;
    final inBufferedWindow = _activeTranscodeHeight == null &&
        !(p.state.buffering) &&
        next >= curPos - const Duration(seconds: 2) &&
        next <= _bufferedPosition - const Duration(milliseconds: 500);

    _lastKnownPosition = next;
    _sliderValueMs = next.inMilliseconds.toDouble();

    // Immediately abort older active HTTP requests only when jumping out of cached window.
    if (_isRemoteStreamUrl && !inBufferedWindow) {
      _streamProxy.cancelActiveFetches();
    }

    if (_activeTranscodeHeight != null) {
      _streamBaseOffset = Duration(seconds: next.inSeconds);
      if (seekGen != _seekGeneration) return;
      await _initAndOpen();
    } else {
      if (seekGen != _seekGeneration) return;
      await p.seek(next);
    }
  }

  void _seekRelative(int seconds) {
    final p = _player;
    if (p == null) return;
    final current = _effectivePosition;
    unawaited(_seekToEffective(current + Duration(seconds: seconds)));

    _indicatorTimer?.cancel();
    setState(() {
      _showForwardIndicator = seconds > 0;
      _showRewindIndicator = seconds < 0;
    });
    _indicatorTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) {
        setState(() {
          _showForwardIndicator = false;
          _showRewindIndicator = false;
        });
      }
    });
  }

  String _formatDuration(Duration d) {
    final totalSec = d.inSeconds.clamp(0, 864000);
    final h = totalSec ~/ 3600;
    final m = (totalSec % 3600) ~/ 60;
    final s = totalSec % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    if (h > 0) return '$h:${two(m)}:${two(s)}';
    return '${two(m)}:${two(s)}';
  }

  static const Map<String, String> _audioLangNames = {
    'en': 'English',
    'eng': 'English',
    'hi': 'Hindi',
    'hin': 'Hindi',
    'ml': 'Malayalam',
    'mal': 'Malayalam',
    'ta': 'Tamil',
    'tam': 'Tamil',
    'te': 'Telugu',
    'tel': 'Telugu',
    'kn': 'Kannada',
    'kan': 'Kannada',
    'es': 'Spanish',
    'spa': 'Spanish',
    'fr': 'French',
    'fre': 'French',
    'fra': 'French',
    'de': 'German',
    'ger': 'German',
    'deu': 'German',
    'ja': 'Japanese',
    'jpn': 'Japanese',
    'ko': 'Korean',
    'kor': 'Korean',
    'it': 'Italian',
    'ita': 'Italian',
    'pt': 'Portuguese',
    'por': 'Portuguese',
    'ru': 'Russian',
    'rus': 'Russian',
    'ar': 'Arabic',
    'ara': 'Arabic',
    'zh': 'Chinese',
    'chi': 'Chinese',
    'zho': 'Chinese',
    'tl': 'Tagalog',
    'tgl': 'Tagalog',
    'und': 'Unknown',
  };

  String _formatTrackLanguage(String rawLang) {
    final clean = rawLang.trim().toLowerCase();
    if (clean.isEmpty) return '';
    return _audioLangNames[clean] ?? clean.toUpperCase();
  }

  AudioTrack? _findMatchingAudioTrack(
    List<AudioTrack> tracks, {
    String? code,
    String? name,
  }) {
    final targetName = name?.trim().toLowerCase() ?? '';
    final targetLang = code != null ? _formatTrackLanguage(code).toLowerCase() : '';
    final targetCode = code?.trim().toLowerCase() ?? '';

    for (final track in tracks) {
      if (track.id == 'auto' || track.id == 'no') continue;
      final trackLang = (track.language ?? '').trim().toLowerCase();
      final formattedTrackLang = _formatTrackLanguage(trackLang).toLowerCase();
      final trackTitle = (track.title ?? '').trim().toLowerCase();

      if (targetCode.isNotEmpty &&
          (trackLang == targetCode ||
              (targetLang.isNotEmpty && formattedTrackLang == targetLang))) {
        return track;
      }
      if (targetName.isNotEmpty &&
          (trackTitle.contains(targetName) ||
              formattedTrackLang == targetName)) {
        return track;
      }
    }
    return null;
  }

  String _trackLabel(dynamic track, int idx) {
    final title = (track.title ?? '').toString().trim();
    final lang = _formatTrackLanguage((track.language ?? '').toString());
    final codec = (track.codec ?? '').toString().trim();
    final parts = <String>[
      if (title.isNotEmpty) title,
      if (lang.isNotEmpty && !title.toLowerCase().contains(lang.toLowerCase()))
        lang,
      if (codec.isNotEmpty) codec.toUpperCase(),
    ];
    if (parts.isEmpty) return 'Track $idx';
    return parts.join(' • ');
  }

  Future<void> _showAudioTracksSheet() async {
    final p = _player;
    if (p == null) return;
    final allTracks = p.state.tracks.audio
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    final visibleEntries = <({int index, AudioTrack track})>[];
    for (var i = 0; i < allTracks.length; i++) {
      if (!widget.disabledAudioIndices.contains(i)) {
        visibleEntries.add((index: i, track: allTracks[i]));
      }
    }
    final fallbackEntries = visibleEntries.isNotEmpty
        ? visibleEntries
        : [
            for (var i = 0; i < allTracks.length; i++)
              (index: i, track: allTracks[i]),
          ];
    final current = p.state.track.audio;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF141724),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 12),
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 18, vertical: 6),
              child: Text(
                'Audio Track',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            ListTile(
              leading: Icon(
                Icons.auto_awesome_rounded,
                color: current.id == 'auto' ? _kAccent : Colors.white54,
              ),
              title: const Text(
                'Auto (Default)',
                style: TextStyle(color: Colors.white, fontSize: 14),
              ),
              trailing: current.id == 'auto'
                  ? const Icon(Icons.check_rounded, color: _kAccent)
                  : null,
              onTap: () {
                if (widget.disabledAudioIndices.contains(0) &&
                    fallbackEntries.isNotEmpty) {
                  p.setAudioTrack(fallbackEntries.first.track);
                } else {
                  p.setAudioTrack(AudioTrack.auto());
                }
                Navigator.pop(ctx);
              },
            ),
            for (var i = 0; i < fallbackEntries.length; i++)
              ListTile(
                leading: Icon(
                  Icons.audiotrack_rounded,
                  color: current.id == fallbackEntries[i].track.id
                      ? _kAccent
                      : Colors.white54,
                ),
                title: Text(
                  _trackLabel(fallbackEntries[i].track, i + 1),
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                ),
                trailing: current.id == fallbackEntries[i].track.id
                    ? const Icon(Icons.check_rounded, color: _kAccent)
                    : null,
                onTap: () {
                  p.setAudioTrack(fallbackEntries[i].track);
                  Navigator.pop(ctx);
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildAudioTrackButton(Player? p) {
    final audioCount = p == null
        ? 0
        : p.state.tracks.audio
              .where((t) => t.id != 'auto' && t.id != 'no')
              .length;
    if (audioCount <= 1) {
      return const SizedBox.shrink();
    }

    String pillText = 'Audio';
    final cur = p!.state.track.audio;
    if (cur.id != 'auto' && cur.id != 'no') {
      final formatted = _formatTrackLanguage((cur.language ?? '').toString());
      if (formatted.isNotEmpty && formatted != 'Unknown') {
        pillText = formatted;
      }
    }

    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Tooltip(
        message: 'Change Movie Audio',
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: _showAudioTracksSheet,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: _kAccent.withValues(alpha: 0.45),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.audiotrack_rounded,
                  color: _kAccent,
                  size: 15,
                ),
                const SizedBox(width: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 96),
                  child: Text(
                    pillText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showSubtitleTracksSheet() async {
    final p = _player;
    if (p == null) return;
    final tracks = p.state.tracks.subtitle
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    final current = p.state.track.subtitle;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF141724),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 12),
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 18, vertical: 6),
              child: Text(
                'Subtitles',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            ListTile(
              leading: Icon(
                Icons.subtitles_off_rounded,
                color: current.id == 'no' ? _kAccent : Colors.white54,
              ),
              title: const Text(
                'Off',
                style: TextStyle(color: Colors.white, fontSize: 14),
              ),
              trailing: current.id == 'no'
                  ? const Icon(Icons.check_rounded, color: _kAccent)
                  : null,
              onTap: () {
                p.setSubtitleTrack(SubtitleTrack.no());
                Navigator.pop(ctx);
              },
            ),
            for (var i = 0; i < tracks.length; i++)
              ListTile(
                leading: Icon(
                  Icons.subtitles_rounded,
                  color: current.id == tracks[i].id ? _kAccent : Colors.white54,
                ),
                title: Text(
                  _trackLabel(tracks[i], i + 1),
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                ),
                trailing: current.id == tracks[i].id
                    ? const Icon(Icons.check_rounded, color: _kAccent)
                    : null,
                onTap: () {
                  p.setSubtitleTrack(tracks[i]);
                  Navigator.pop(ctx);
                },
              ),
            if (tracks.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                child: Text(
                  'No embedded subtitle tracks detected in this file.',
                  style: TextStyle(color: Colors.white54, fontSize: 12.5),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _configureNativePlayerProperties(
    NativePlayer native, {
    int? scaleHeight,
    bool forceHwCheck = true,
  }) async {
    final isServerTranscode = _activeTranscodeHeight != null;
    final dataSaver = _dataSaverMode || (scaleHeight != null);
    final isLowTier = scaleHeight != null && scaleHeight <= 480;
    var isSwDecode = false;
    if (forceHwCheck) {
      try {
        final curHw = (await native.getProperty('hwdec-current')).trim();
        isSwDecode = curHw.isEmpty || curHw == 'no';
      } catch (_) {
        isSwDecode = false;
      }
    }
    final readaheadSecs = _slowNetworkCushionActive
        ? '32'
        : (scaleHeight != null
              ? (scaleHeight <= 360 ? '14' : (scaleHeight <= 480 ? '18' : '22'))
              : '20');
    final maxDemuxBytes = _slowNetworkCushionActive
        ? '32MiB'
        : (scaleHeight != null
              ? (scaleHeight <= 360
                    ? '12MiB'
                    : (scaleHeight <= 480 ? '16MiB' : '22MiB'))
              : (isServerTranscode ? '16MiB' : '24MiB'));
    final pauseWaitSecs = _slowNetworkCushionActive ? '5.0' : '2.5';

    await Future.wait([
      native.setProperty('cache', 'yes'),
      native.setProperty('cache-on-disk', 'no'),
      native.setProperty('demuxer-max-bytes', maxDemuxBytes),
      native.setProperty('demuxer-max-back-bytes', isLowTier ? '2MiB' : '4MiB'),
      native.setProperty('demuxer-readahead-secs', readaheadSecs),
      native.setProperty('cache-secs', readaheadSecs),
      native.setProperty('demuxer-lavf-probesize', '327680'),
      native.setProperty('demuxer-lavf-analyzeduration', '0.5'),
      native.setProperty('cache-pause', 'yes'),
      native.setProperty('cache-pause-initial', 'yes'),
      native.setProperty('cache-pause-wait', pauseWaitSecs),
      native.setProperty('network-timeout', '30'),
      native.setProperty('hr-seek', 'no'),
      native.setProperty('hr-seek-framedrop', 'yes'),
      native.setProperty('framedrop', 'decoder+vo'),
      native.setProperty('audio-display', 'no'),
      native.setProperty('video-sync', 'audio'),
      native.setProperty('initial-audio-sync', 'yes'),
      native.setProperty('audio-pitch-correction', 'yes'),
      native.setProperty('vd-lavc-threads', '0'),
      native.setProperty('ad-lavc-threads', '0'),
      native.setProperty('vd-lavc-fast', 'yes'),
      native.setProperty(
        'vd-lavc-skiploopfilter',
        (dataSaver || isSwDecode) ? 'all' : 'nonref',
      ),
      native.setProperty(
        'vd-lavc-framedrop',
        (dataSaver || isSwDecode) ? 'nonref' : 'default',
      ),
      native.setProperty('scale', 'bilinear'),
      native.setProperty('cscale', 'bilinear'),
      native.setProperty('dscale', 'bilinear'),
      native.setProperty('dither-depth', 'no'),
      native.setProperty('correct-downscaling', 'no'),
      native.setProperty('linear-downscaling', 'no'),
      native.setProperty('hwdec-codecs', 'all'),
      native.setProperty('hwdec', 'mediacodec,mediacodec-copy,auto-safe'),
      native.setProperty(
        'stream-lavf-o',
        'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=3,tcp_nodelay=1,rw_timeout=30000000',
      ),
    ]);
  }

  /// Dynamically expands mpv's readahead and pause-wait cushion when repeated
  /// buffering occurs on slow networks, preventing rapid play/pause stutter loops.
  Future<void> _setSlowNetworkCushion(bool enabled) async {
    if (_slowNetworkCushionActive == enabled) return;
    if (mounted) {
      setState(() => _slowNetworkCushionActive = enabled);
    } else {
      _slowNetworkCushionActive = enabled;
    }
    final p = _player;
    if (p == null || p.platform is! NativePlayer) return;
    final native = p.platform as NativePlayer;
    try {
      await Future.wait([
        native.setProperty('cache-pause-wait', enabled ? '5.0' : '2.5'),
        native.setProperty('demuxer-readahead-secs', enabled ? '32' : '20'),
        native.setProperty('cache-secs', enabled ? '32' : '20'),
        native.setProperty('demuxer-max-bytes', enabled ? '32MiB' : '24MiB'),
      ]);
    } catch (_) {}
  }

  /// Pauses playback when buffered ahead drops below 1.5s and holds through a
  /// minimum dwell timeout until at least 4.0s is buffered ahead so rapid
  /// same-second buffer fluctuations never trigger instant play/pause stutters.
  void _evaluateBufferGuard() {
    if (!mounted) return;
    final p = _player;
    if (p == null ||
        !_hasFirstFrame ||
        !_isRemoteStreamUrl ||
        _isSeekingSlider ||
        _isHorizontalSeeking ||
        _awaitingInitialResumeSeek ||
        _recoveringConnection) {
      return;
    }

    final pos = _effectivePosition;
    final dur = _effectiveDuration;
    final bufferAheadMs = (_bufferedPosition - pos).inMilliseconds;
    final remainingMs =
        dur > Duration.zero ? (dur - pos).inMilliseconds : 99999999;

    if (!_isBufferGuardActive) {
      if (!_userPausedPlayback &&
          p.state.playing &&
          remainingMs > 4500 &&
          bufferAheadMs < 1500) {
        final now = DateTime.now();
        _rebufferTimestamps.removeWhere((t) => now.difference(t).inSeconds > 40);
        _rebufferTimestamps.add(now);
        if (_rebufferTimestamps.length >= 2 && !_slowNetworkCushionActive) {
          unawaited(_setSlowNetworkCushion(true));
        }
        _bufferGuardTimer?.cancel();
        _bufferGuardTimer = Timer.periodic(
          const Duration(milliseconds: 250),
          (_) => _evaluateBufferGuard(),
        );
        setState(() {
          _isBufferGuardActive = true;
          _bufferGuardStartedAt = now;
        });
        unawaited(p.pause());
      }
      return;
    }

    if (_userPausedPlayback) {
      _bufferGuardTimer?.cancel();
      setState(() {
        _isBufferGuardActive = false;
        _bufferGuardStartedAt = null;
      });
      return;
    }

    final started = _bufferGuardStartedAt ?? DateTime.now();
    final elapsedMs = DateTime.now().difference(started).inMilliseconds;
    final nearEof = dur > Duration.zero &&
        _bufferedPosition >= dur - const Duration(seconds: 2) &&
        elapsedMs >= 1000;
    final caughtTarget = elapsedMs >= 2000 && bufferAheadMs >= 4000;
    final slowCapFallback = elapsedMs >= 12000 && bufferAheadMs >= 3000;

    if (nearEof || caughtTarget || slowCapFallback) {
      _bufferGuardTimer?.cancel();
      setState(() {
        _isBufferGuardActive = false;
        _bufferGuardStartedAt = null;
      });
      unawaited(p.play());
    }
  }

  /// Automatically engages fast software-decode tuning if a 4K+ stream could not
  /// attach hardware MediaCodec (e.g. 10-bit HEVC on 8-bit hardware decoders).
  Future<void> _applyAuto4kDecodeGuard() async {
    if (_applied4kSwTuning) return;
    _applied4kSwTuning = true;
    final p = _player;
    if (p == null || p.platform is! NativePlayer) return;
    final native = p.platform as NativePlayer;
    try {
      final curHw = (await native.getProperty('hwdec-current')).trim();
      if (curHw.isEmpty || curHw == 'no') {
        await Future.wait([
          native.setProperty('vd-lavc-fast', 'yes'),
          native.setProperty('vd-lavc-skiploopfilter', 'all'),
          native.setProperty('vd-lavc-framedrop', 'nonref'),
          native.setProperty('framedrop', 'decoder+vo'),
        ]);
      }
    } catch (_) {}
  }

  Future<bool> _probeServerTranscodeAvailable(int height, int startSec) async {
    final cached = _serverTranscodeSupported;
    if (cached != null) return cached;
    final url = _buildTranscodeUrl(height, startSec);
    if (url == null) {
      _serverTranscodeSupported = false;
      return false;
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final req = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 3));
      req.followRedirects = true;
      req.headers.set(HttpHeaders.userAgentHeader, 'MRDb/1.0');
      final resp = await req.close().timeout(const Duration(seconds: 3));
      final ok = resp.statusCode == HttpStatus.ok ||
          resp.statusCode == HttpStatus.partialContent;
      unawaited(
        resp.detachSocket().then((s) => s.destroy()).catchError((_) {}),
      );
      _serverTranscodeSupported = ok;
      return ok;
    } catch (_) {
      _serverTranscodeSupported = false;
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _applyQualitySelection({
    required int val,
    bool fromUser = true,
    bool keepAutoAbr = false,
  }) async {
    final p = _player;
    if (p == null) return;

    if (_activeTranscodeHeight == null && _originalHeight == null) {
      final h = p.state.height ?? p.state.track.video.h;
      if (h != null && h > 0) {
        _originalHeight = h;
      }
    }

    int? targetHeight;
    bool nextDataSaver = false;
    bool nextAutoAbr = keepAutoAbr;

    if (val == -2) {
      // Auto (ABR): Mobile defaults to 480p Data Saver, WiFi defaults to adaptive/original.
      nextAutoAbr = true;
      if (_isMobileTransport(_lastTransport)) {
        nextDataSaver = true;
        targetHeight = (_originalHeight == null || _originalHeight! > 480)
            ? 480
            : null;
      } else {
        nextDataSaver = false;
        targetHeight = null;
      }
    } else if (val == -1) {
      // Data Saver (480p low-data mode)
      nextDataSaver = true;
      nextAutoAbr = keepAutoAbr;
      targetHeight = (_originalHeight == null || _originalHeight! > 480)
          ? 480
          : 360;
    } else if (val == 0) {
      nextDataSaver = false;
      nextAutoAbr = keepAutoAbr;
      targetHeight = null;
    } else {
      nextDataSaver = false;
      nextAutoAbr = keepAutoAbr;
      targetHeight = val;
    }

    if (fromUser && val != -2) {
      nextAutoAbr = false;
    }

    setState(() {
      _autoAbrMode = nextAutoAbr;
      _dataSaverMode = nextDataSaver;
      _selectedScaleHeight = targetHeight;
    });

    final curPos = _effectivePosition;
    var usedServerTranscode = false;

    if (targetHeight != null && _isRemoteStreamUrl) {
      final hasTranscode = await _probeServerTranscodeAvailable(
        targetHeight,
        curPos.inSeconds,
      );
      if (!mounted) return;
      if (hasTranscode) {
        usedServerTranscode = true;
        _lastKnownPosition = curPos;
        _sliderValueMs = curPos.inMilliseconds.toDouble();
        _activeTranscodeHeight = targetHeight;
        _selectedScaleHeight = targetHeight;
        _streamBaseOffset = Duration(seconds: curPos.inSeconds);
        await _initAndOpen();
        return;
      }
    }

    // Returning from server-transcoded stream back to Original stream.
    if (!usedServerTranscode &&
        _activeTranscodeHeight != null &&
        targetHeight == null) {
      _lastKnownPosition = curPos;
      _sliderValueMs = curPos.inMilliseconds.toDouble();
      _activeTranscodeHeight = null;
      _selectedScaleHeight = null;
      _streamBaseOffset = Duration.zero;
      await _initAndOpen();
      return;
    }

    if (p.platform is NativePlayer) {
      final native = p.platform as NativePlayer;
      await _configureNativePlayerProperties(
        native,
        scaleHeight: targetHeight,
        forceHwCheck: true,
      );
    }
    if (mounted) {
      setState(() {
        _activeTranscodeHeight = null;
        _selectedScaleHeight = targetHeight;
      });
    }
  }

  void _onVerticalDragStart(bool isLeft, DragStartDetails details) {
    _dragHideTimer?.cancel();
    setState(() {
      _activeDragType = isLeft ? 'brightness' : 'volume';
      _dragStartValue = isLeft ? _brightness : _volume;
      _dragStartY = details.globalPosition.dy;
    });
  }

  Future<void> _onVerticalDragUpdate(
    bool isLeft,
    DragUpdateDetails details,
    double viewHeight,
  ) async {
    final sensitivity = (viewHeight * 0.6).clamp(160.0, 500.0);
    final delta = (_dragStartY - details.globalPosition.dy) / sensitivity;
    if (isLeft) {
      final next = (_dragStartValue + delta).clamp(0.01, 1.0);
      setState(() {
        _activeDragType = 'brightness';
        _brightness = next;
      });
      try {
        await _controlsChannel.invokeMethod<void>('setBrightness', {
          'value': next,
        });
      } catch (_) {}
    } else {
      final next = (_dragStartValue + delta).clamp(0.0, 1.0);
      setState(() {
        _activeDragType = 'volume';
        _volume = next;
      });
      try {
        await _controlsChannel.invokeMethod<void>('setVolume', {'value': next});
      } catch (_) {
        await _player?.setVolume(next * 100.0);
      }
    }
  }

  void _onVerticalDragEnd() {
    _dragHideTimer?.cancel();
    _dragHideTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) {
        setState(() => _activeDragType = null);
      }
    });
  }

  void _onHorizontalDragStart(DragStartDetails details) {
    final total = _effectiveDuration;
    if (total <= Duration.zero) return;
    _hideTimer?.cancel();
    final curPos = _effectivePosition;
    setState(() {
      _isHorizontalSeeking = true;
      _isSeekingSlider = true;
      _horizontalDragStartX = details.globalPosition.dx;
      _horizontalSeekStartPos = curPos;
      _horizontalSeekTarget = curPos;
      _sliderValueMs = curPos.inMilliseconds.toDouble();
    });
  }

  void _onHorizontalDragUpdate(DragUpdateDetails details, double viewWidth) {
    if (!_isHorizontalSeeking || viewWidth <= 0) return;
    final total = _effectiveDuration;
    if (total <= Duration.zero) return;
    final dx = details.globalPosition.dx - _horizontalDragStartX;
    final fullSwipeSeconds = (total.inSeconds * 0.14).clamp(75.0, 210.0);
    final deltaMs = ((dx / viewWidth) * fullSwipeSeconds * 1000).round();
    final nextMs = (_horizontalSeekStartPos.inMilliseconds + deltaMs)
        .clamp(0, total.inMilliseconds);
    final next = Duration(milliseconds: nextMs);
    setState(() {
      _horizontalSeekTarget = next;
      _sliderValueMs = nextMs.toDouble();
    });
  }

  Future<void> _onHorizontalDragEnd() async {
    if (!_isHorizontalSeeking) return;
    final target = _horizontalSeekTarget;
    setState(() {
      _isHorizontalSeeking = false;
      _isSeekingSlider = false;
    });
    await _seekToEffective(target);
    if (mounted) _scheduleHideControls();
  }

  void _onHorizontalDragCancel() {
    if (!_isHorizontalSeeking) return;
    setState(() {
      _isHorizontalSeeking = false;
      _isSeekingSlider = false;
      _sliderValueMs = _effectivePosition.inMilliseconds.toDouble();
    });
  }

  Future<void> _toggleCenterPlayPause() async {
    final p = _player;
    if (p == null) return;
    if (_isBufferGuardActive) {
      _bufferGuardTimer?.cancel();
      setState(() {
        _isBufferGuardActive = false;
        _bufferGuardStartedAt = null;
        _userPausedPlayback = true;
      });
      await p.pause();
      return;
    }
    if (p.state.buffering) return;
    final willPlay = !p.state.playing;
    _userPausedPlayback = !willPlay;
    await p.playOrPause();
    if (!mounted) return;
    _centerIndicatorTimer?.cancel();
    setState(() {
      _centerIndicatorPlaying = willPlay;
      _showCenterPlayPauseIndicator = true;
    });
    _centerIndicatorTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) {
        setState(() => _showCenterPlayPauseIndicator = false);
      }
    });
    if (willPlay && _showControls) {
      _scheduleHideControls();
    }
  }

  Future<void> _startLongPressSpeed() async {
    final p = _player;
    if (p == null || _isLongPressSpeed) return;
    if (!p.state.playing || p.state.buffering) return;
    _rateBeforeLongPress = p.state.rate;
    await p.setRate(2.0);
    if (mounted) {
      setState(() => _isLongPressSpeed = true);
    }
  }

  Future<void> _endLongPressSpeed() async {
    if (!_isLongPressSpeed) return;
    final p = _player;
    if (p != null) {
      await p.setRate(_rateBeforeLongPress);
    }
    if (mounted) {
      setState(() => _isLongPressSpeed = false);
    }
  }

  List<int> _availableQualityValues() {
    final orig = _originalHeight;
    final list = <int>[
      -1, // Data Saver (480p)
      -2, // Auto (ABR)
      0,  // Original
      if (orig == null || orig > 1080) 1080,
      if (orig == null || orig > 720) 720,
      if (orig == null || orig > 480) 480,
      if (orig == null || orig > 360) 360,
    ];
    final selected = _selectedScaleHeight;
    if (selected != null && !list.contains(selected)) {
      list.add(selected);
    }
    return list;
  }

  Widget _buildPlayerDownloadButton() {
    return ListenableBuilder(
      listenable: MovieDownloadService.instance,
      builder: (btnContext, _) {
        final dlSvc = MovieDownloadService.instance;
        final existing = dlSvc.findByUrlOrKey(
          url: widget.streamUrl,
          progressKey: _effectiveProgressKey,
        );
        final isDownloading = existing?.isActive == true;
        final isDone = existing?.isCompleted == true && existing?.hasLocalFile == true;

        return IconButton(
          tooltip: isDone
              ? 'Downloaded'
              : (isDownloading ? 'Downloading ${existing!.percentage}%' : 'Download Movie'),
          onPressed: () async {
            HapticFeedback.lightImpact();
            if (isDone || isDownloading) {
              if (!mounted) return;
              ScaffoldMessenger.maybeOf(context)
                ?..clearSnackBars()
                ..showSnackBar(
                  SnackBar(
                    behavior: SnackBarBehavior.floating,
                    backgroundColor: const Color(0xFF171C2A),
                    content: Text(
                      isDone
                          ? 'Saved in Downloads/MRDb'
                          : 'Downloading in background (${existing!.percentage}%)',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                );
              return;
            }
            final clean = _cleanTitle(widget.title);
            final res = await dlSvc.startUrlDownload(
              id: MovieDownloadService.canonicalIdForUrl(widget.streamUrl),
              title: clean.isNotEmpty ? clean : widget.title,
              fileName: widget.title,
              url: widget.streamUrl,
              thumbUrl: widget.thumbnailUrl ?? '',
              quality: widget.formatLabel ?? '',
              progressKey: _effectiveProgressKey,
              disabledAudioIndices: widget.disabledAudioIndices,
            );
            if (!mounted) return;
            ScaffoldMessenger.maybeOf(context)
              ?..clearSnackBars()
              ..showSnackBar(
                SnackBar(
                  behavior: SnackBarBehavior.floating,
                  backgroundColor: const Color(0xFF171C2A),
                  content: Text(
                    res.message,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              );
          },
          icon: isDownloading
              ? SizedBox(
                  width: 20,
                  height: 20,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      CircularProgressIndicator(
                        value: existing!.totalBytes > 0 ? existing.progress : null,
                        strokeWidth: 2,
                        color: _kAccent,
                      ),
                      const Icon(
                        Icons.arrow_downward_rounded,
                        color: _kAccent,
                        size: 11,
                      ),
                    ],
                  ),
                )
              : Icon(
                  isDone
                      ? Icons.download_done_rounded
                      : Icons.download_rounded,
                  color: isDone ? _kAccent : Colors.white,
                  size: 21,
                ),
        );
      },
    );
  }

  Widget _buildOwnerDataPill() {
    return ValueListenableBuilder<StreamNetworkStats>(
      valueListenable: _streamProxy.stats,
      builder: (_, net, _) {
        final used = _isRemoteStreamUrl ? _displaySessionDownloadedBytes : 0;
        final label = _isRemoteStreamUrl
            ? StreamNetworkStats.formatDataBytes(used)
            : '0 B • Offline';
        return InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () {
            _hideTimer?.cancel();
            unawaited(_showOwnerDataUsageSheet());
          },
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 4),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: _kAccent.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: _kAccent.withValues(alpha: 0.35)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.data_usage_rounded,
                  color: _kAccent,
                  size: 14,
                ),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildOwnerFloatingMeter() {
    return Positioned(
      top: 10,
      right: 14,
      child: SafeArea(
        bottom: false,
        child: ValueListenableBuilder<StreamNetworkStats>(
          valueListenable: _streamProxy.stats,
          builder: (_, net, _) {
            final used = _isRemoteStreamUrl ? _displaySessionDownloadedBytes : 0;
            final total = _displayTotalVideoBytes;
            final usedStr = StreamNetworkStats.formatDataBytes(used);
            final totalStr = StreamNetworkStats.formatDataBytes(total);
            final speedStr = net.bytesPerSecond > 1024
                ? ' • ${net.formattedSpeed()}'
                : (total > used ? ' • Total $totalStr' : '');
            return GestureDetector(
              onTap: _showOwnerDataUsageSheet,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.58),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: _kAccent.withValues(alpha: 0.32)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.data_usage_rounded,
                      color: _kAccent,
                      size: 13,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      _isRemoteStreamUrl ? '$usedStr$speedStr' : '0 B net • Offline',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _showOwnerDataUsageSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF141724),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (ctx, setSheetState) => ValueListenableBuilder<StreamNetworkStats>(
            valueListenable: _streamProxy.stats,
            builder: (_, net, _) {
              final sessionBytes =
                  _isRemoteStreamUrl ? _displaySessionDownloadedBytes : 0;
              final totalVideoBytes = _displayTotalVideoBytes;
              final savedBytes =
                  _isRemoteStreamUrl ? _displayCacheSavedBytes : 0;
              final aheadSec = math.max(
                0.0,
                (_bufferedPosition - _effectivePosition).inMilliseconds / 1000.0,
              );
              final fileLabel = !_isRemoteStreamUrl
                  ? 'Local Offline File'
                  : (net.totalBytes > 0
                      ? net.formattedTotalFile()
                      : 'Detecting...');
              final speedLabel = !_isRemoteStreamUrl
                  ? '0 B/s (Offline)'
                  : (net.bytesPerSecond > 0
                      ? net.formattedSpeed()
                      : 'Idle (10s cap / paused)');

              Widget statRow(String label, String value, {Color? valueColor}) {
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 6,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        label,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                        ),
                      ),
                      Text(
                        value,
                        style: TextStyle(
                          color: valueColor ?? Colors.white,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                );
              }

              return ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 14),
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 4,
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.data_usage_rounded,
                          color: _kAccent,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Data Usage • ${_cleanTitle(widget.title)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  statRow(
                    'Session Data Used',
                    StreamNetworkStats.formatDataBytes(sessionBytes),
                    valueColor: _kAccent,
                  ),
                  statRow(
                    'Total Used (This Video)',
                    StreamNetworkStats.formatDataBytes(totalVideoBytes),
                  ),
                  statRow(
                    'Saved From Cache',
                    StreamNetworkStats.formatDataBytes(savedBytes),
                    valueColor: const Color(0xFF64D2FF),
                  ),
                  statRow('Video File Size', fileLabel),
                  statRow('Live Speed', speedLabel),
                  statRow(
                    'Buffered Ahead',
                    '${aheadSec.toStringAsFixed(1)}s / 10.0s max',
                  ),
                  const Divider(color: Colors.white12, height: 18),
                  SwitchListTile(
                    dense: true,
                    activeThumbColor: _kAccent,
                    title: const Text(
                      'Show live meter during playback',
                      style: TextStyle(color: Colors.white, fontSize: 13.5),
                    ),
                    value: _pinDataOverlay,
                    onChanged: (v) async {
                      setState(() => _pinDataOverlay = v);
                      setSheetState(() {});
                      try {
                        final prefs = await SharedPreferences.getInstance();
                        await prefs.setBool(_kOwnerPinMeterKey, v);
                      } catch (_) {}
                    },
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 4, 18, 4),
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white70,
                        side: const BorderSide(color: Colors.white24),
                      ),
                      onPressed: () async {
                        await _resetOwnerDataUsageForVideo();
                        if (ctx.mounted) setSheetState(() {});
                      },
                      icon: const Icon(Icons.restart_alt_rounded, size: 18),
                      label: const Text('Reset Data Counter for This Video'),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    if (mounted && (_player?.state.playing ?? false)) {
      _scheduleHideControls();
    }
  }

  Widget _buildQualityDropdownButton() {
    final activeHeight = _activeTranscodeHeight ?? _selectedScaleHeight;
    final selectedMenuVal = _dataSaverMode
        ? -1
        : (_autoAbrMode ? -2 : (activeHeight ?? 0));
    final pillLabel = _dataSaverMode
        ? 'Data Saver'
        : (_autoAbrMode
            ? (activeHeight != null ? 'Auto ${activeHeight}p' : 'Auto')
            : (activeHeight != null ? '${activeHeight}p' : 'Original'));
    final options = _availableQualityValues();

    String qualityTitle(int val) {
      if (val == -1) return 'Data Saver';
      if (val == -2) return 'Auto';
      if (val == 0) return 'Original';
      return '${val}p';
    }

    return PopupMenuButton<int>(
      tooltip: 'Video Quality',
      color: const Color(0xFF141724),
      elevation: 8,
      offset: const Offset(0, 38),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
      ),
      onOpened: () => _hideTimer?.cancel(),
      onCanceled: _scheduleHideControls,
      onSelected: (val) {
        _scheduleHideControls();
        unawaited(_applyQualitySelection(val: val, fromUser: true));
      },
      itemBuilder: (_) => [
        for (final val in options)
          PopupMenuItem<int>(
            value: val,
            height: 38,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.check_rounded,
                  size: 16,
                  color: val == selectedMenuVal ? _kAccent : Colors.transparent,
                ),
                const SizedBox(width: 8),
                Text(
                  qualityTitle(val),
                  style: TextStyle(
                    color: val == selectedMenuVal ? _kAccent : Colors.white,
                    fontSize: 13.5,
                    fontWeight: val == selectedMenuVal
                        ? FontWeight.w700
                        : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
      ],
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 4),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: (activeHeight != null ? _kAccent : Colors.white)
                .withValues(alpha: 0.28),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              pillLabel,
              style: TextStyle(
                color: activeHeight != null ? _kAccent : Colors.white,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            Icon(
              Icons.arrow_drop_down_rounded,
              size: 17,
              color: activeHeight != null ? _kAccent : Colors.white70,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showSpeedSheet() async {
    final p = _player;
    if (p == null) return;
    const speeds = [0.75, 1.0, 1.25, 1.5, 2.0];
    final currentRate = p.state.rate;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF141724),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 12),
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 18, vertical: 6),
              child: Text(
                'Playback Speed',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            for (final speed in speeds)
              ListTile(
                title: Text(
                  '${speed}x',
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                ),
                trailing: (currentRate - speed).abs() < 0.05
                    ? const Icon(Icons.check_rounded, color: _kAccent)
                    : null,
                onTap: () {
                  p.setRate(speed);
                  Navigator.pop(ctx);
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _openExternally() async {
    final target = (widget.fallbackWebUrl?.isNotEmpty ?? false)
        ? widget.fallbackWebUrl!
        : widget.streamUrl;
    final uri = Uri.tryParse(target);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  bool get _hasThumbnailSource {
    final local = _resolvedThumbPath?.trim() ?? '';
    if (local.isNotEmpty && File(local).existsSync()) return true;
    final url = widget.thumbnailUrl?.trim() ?? '';
    return url.isNotEmpty;
  }

  @override
  Widget build(BuildContext context) {
    final p = _player;
    final duration = _effectiveDuration;
    final hasKnownDuration = duration > Duration.zero;
    final maxMs = hasKnownDuration ? duration.inMilliseconds.toDouble() : 1.0;
    final clampedPosMs = hasKnownDuration
        ? _sliderValueMs.clamp(0.0, maxMs)
        : 0.0;
    final clampedBufMs = hasKnownDuration
        ? _bufferedPosition.inMilliseconds
            .toDouble()
            .clamp(clampedPosMs, maxMs)
        : 0.0;
    final displayPosDuration = Duration(
      milliseconds: _isHorizontalSeeking
          ? _horizontalSeekTarget.inMilliseconds
          : (hasKnownDuration
                ? clampedPosMs.round()
                : _sliderValueMs.round().clamp(0, 864000000)),
    );
    final buffering = p?.state.buffering ?? false;
    final bufferAheadMs = (_bufferedPosition - _effectivePosition).inMilliseconds;
    final hasPreCachedAhead = _hasFirstFrame &&
        (!_isRemoteStreamUrl || bufferAheadMs >= 1500);
    final showLoading =
        !_hasFirstFrame ||
        _isBufferGuardActive ||
        (buffering && !hasPreCachedAhead);
    final playing = p?.state.playing ?? false;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _exitPlayer();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            if (_videoController != null)
              Center(
                child: Video(
                  controller: _videoController!,
                  controls: NoVideoControls,
                  fit: _videoFit,
                ),
              ),

            if (_hasThumbnailSource)
              IgnorePointer(
                child: AnimatedOpacity(
                  opacity: _hasFirstFrame ? 0.0 : 1.0,
                  duration: const Duration(milliseconds: 280),
                  curve: Curves.easeOut,
                  child: MkvStreamThumbnailBackdrop(
                    thumbnailPath: _resolvedThumbPath,
                    thumbnailUrl: widget.thumbnailUrl,
                  ),
                ),
              ),

            GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragStart: _onHorizontalDragStart,
              onHorizontalDragUpdate: (d) => _onHorizontalDragUpdate(
                d,
                MediaQuery.sizeOf(context).width,
              ),
              onHorizontalDragEnd: (_) => _onHorizontalDragEnd(),
              onHorizontalDragCancel: _onHorizontalDragCancel,
              child: Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _toggleControls,
                      onDoubleTap: () => _seekRelative(-10),
                      onLongPressStart: (_) => _startLongPressSpeed(),
                      onLongPressEnd: (_) => _endLongPressSpeed(),
                      onLongPressCancel: _endLongPressSpeed,
                      onVerticalDragStart: (d) => _onVerticalDragStart(true, d),
                      onVerticalDragUpdate: (d) => _onVerticalDragUpdate(
                        true,
                        d,
                        MediaQuery.sizeOf(context).height,
                      ),
                      onVerticalDragEnd: (_) => _onVerticalDragEnd(),
                      onVerticalDragCancel: _onVerticalDragEnd,
                    ),
                  ),
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _toggleControls,
                      onDoubleTap: _toggleCenterPlayPause,
                      onLongPressStart: (_) => _startLongPressSpeed(),
                      onLongPressEnd: (_) => _endLongPressSpeed(),
                      onLongPressCancel: _endLongPressSpeed,
                    ),
                  ),
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _toggleControls,
                      onDoubleTap: () => _seekRelative(10),
                      onLongPressStart: (_) => _startLongPressSpeed(),
                      onLongPressEnd: (_) => _endLongPressSpeed(),
                      onLongPressCancel: _endLongPressSpeed,
                      onVerticalDragStart: (d) => _onVerticalDragStart(false, d),
                      onVerticalDragUpdate: (d) => _onVerticalDragUpdate(
                        false,
                        d,
                        MediaQuery.sizeOf(context).height,
                      ),
                      onVerticalDragEnd: (_) => _onVerticalDragEnd(),
                      onVerticalDragCancel: _onVerticalDragEnd,
                    ),
                  ),
                ],
              ),
            ),

            if (_isHorizontalSeeking && hasKnownDuration)
              IgnorePointer(
                child: Center(
                  child: Container(
                    width: 210,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.78),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: _kAccent.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Builder(
                      builder: (_) {
                        final deltaSec = (_horizontalSeekTarget -
                                _horizontalSeekStartPos)
                            .inSeconds;
                        final deltaPrefix = deltaSec >= 0 ? '+' : '';
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  deltaSec >= 0
                                      ? Icons.fast_forward_rounded
                                      : Icons.fast_rewind_rounded,
                                  color: _kAccent,
                                  size: 20,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  '$deltaPrefix${deltaSec}s',
                                  style: const TextStyle(
                                    color: _kAccent,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            Text(
                              '${_formatDuration(_horizontalSeekTarget)} / ${_formatDuration(duration)}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 8),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: LinearProgressIndicator(
                                value: (clampedPosMs / maxMs).clamp(0.0, 1.0),
                                minHeight: 4,
                                backgroundColor: Colors.white24,
                                valueColor:
                                    const AlwaysStoppedAnimation<Color>(
                                  _kAccent,
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),

            if (_activeDragType != null)
              IgnorePointer(
                child: Center(
                  child: Container(
                    width: 156,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.74),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.14),
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              _activeDragType == 'brightness'
                                  ? Icons.brightness_6_rounded
                                  : (_volume <= 0.01
                                        ? Icons.volume_off_rounded
                                        : Icons.volume_up_rounded),
                              color: _kAccent,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '${((_activeDragType == 'brightness' ? _brightness : _volume) * 100).round()}%',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: _activeDragType == 'brightness'
                                ? _brightness
                                : _volume,
                            minHeight: 5,
                            backgroundColor: Colors.white24,
                            valueColor: const AlwaysStoppedAnimation<Color>(
                              _kAccent,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            if (_isLongPressSpeed)
              Positioned(
                top: 22,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: _kAccent.withValues(alpha: 0.5),
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.fast_forward_rounded,
                            color: _kAccent,
                            size: 18,
                          ),
                          SizedBox(width: 6),
                          Text(
                            '2x Speed',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

            if (_showCenterPlayPauseIndicator)
              IgnorePointer(
                child: Center(
                  child: AnimatedOpacity(
                    opacity: _showCenterPlayPauseIndicator ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 160),
                    child: Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.62),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.2),
                        ),
                      ),
                      child: Icon(
                        _centerIndicatorPlaying
                            ? Icons.play_arrow_rounded
                            : Icons.pause_rounded,
                        color: Colors.white,
                        size: 42,
                      ),
                    ),
                  ),
                ),
              ),

            IgnorePointer(
              child: Row(
                children: [
                  Expanded(
                    child: AnimatedOpacity(
                      opacity: _showRewindIndicator ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 160),
                      child: const Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.fast_rewind_rounded,
                              color: Colors.white,
                              size: 42,
                            ),
                            SizedBox(height: 4),
                            Text(
                              '-10s',
                              style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: AnimatedOpacity(
                      opacity: _showForwardIndicator ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 160),
                      child: const Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.fast_forward_rounded,
                              color: Colors.white,
                              size: 42,
                            ),
                            SizedBox(height: 4),
                            Text(
                              '+10s',
                              style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            if (_errorMessage == null && showLoading)
              const IgnorePointer(
                child: Center(
                  child: CircularProgressIndicator(
                    color: _kAccent,
                    strokeWidth: 3,
                  ),
                ),
              ),

            // Visual-only HUD gradient (never blocks gestures)
            IgnorePointer(
              child: AnimatedOpacity(
                opacity: _showControls ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 200),
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0.0, 0.25, 0.72, 1.0],
                      colors: [
                        Colors.black.withValues(alpha: 0.78),
                        Colors.transparent,
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.84),
                      ],
                    ),
                  ),
                ),
              ),
            ),

            if (_isOwner &&
                !_showControls &&
                _pinDataOverlay &&
                _errorMessage == null)
              _buildOwnerFloatingMeter(),

            // Top Bar (only occupies top strip so left/right gestures always work)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                bottom: false,
                child: AnimatedOpacity(
                  opacity: _showControls ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 200),
                  child: IgnorePointer(
                    ignoring: !_showControls,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Row(
                        children: [
                          IconButton(
                            icon: const Icon(
                              Icons.arrow_back_rounded,
                              color: Colors.white,
                            ),
                            onPressed: _exitPlayer,
                          ),
                          Expanded(
                            child: Text(
                              _cleanTitle(widget.title),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (_isOwner && _useLocalProxy) _buildOwnerDataPill(),
                          if (_useLocalProxy) _buildQualityDropdownButton(),
                          if (_isRemoteStreamUrl &&
                              widget.allowDownload &&
                              !_isHlsStreamUrl(widget.streamUrl))
                            _buildPlayerDownloadButton(),
                          _buildAudioTrackButton(p),
                          if (p != null &&
                              p.state.tracks.subtitle
                                  .where((t) => t.id != 'auto' && t.id != 'no')
                                  .isNotEmpty)
                            IconButton(
                              tooltip: 'Subtitles',
                              icon: const Icon(
                                Icons.subtitles_rounded,
                                color: Colors.white,
                                size: 21,
                              ),
                              onPressed: _showSubtitleTracksSheet,
                            ),
                          Padding(
                            padding: const EdgeInsets.only(right: 2),
                            child: Tooltip(
                              message: 'Playback Speed',
                              child: InkWell(
                                borderRadius: BorderRadius.circular(14),
                                onTap: _showSpeedSheet,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.08),
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  child: Text(
                                    '${(p?.state.rate ?? 1.0) == 1.0 ? '1' : (p?.state.rate ?? 1.0).toString().replaceAll(RegExp(r'\.?0+$'), '')}x',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Aspect Fit',
                            icon: Icon(
                              _videoFit == BoxFit.contain
                                  ? Icons.fit_screen_rounded
                                  : Icons.crop_free_rounded,
                              color: Colors.white,
                              size: 21,
                            ),
                            onPressed: () {
                              setState(() {
                                _videoFit = _videoFit == BoxFit.contain
                                    ? BoxFit.cover
                                    : BoxFit.contain;
                              });
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // Center Play/Pause/Skip (compact min-size so left/right halves stay interactive)
            if (_errorMessage == null && !showLoading && p != null)
              Center(
                child: AnimatedOpacity(
                  opacity: _showControls ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 200),
                  child: IgnorePointer(
                    ignoring: !_showControls,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Material(
                          color: Colors.black.withValues(alpha: 0.42),
                          shape: const CircleBorder(),
                          child: IconButton(
                            iconSize: 30,
                            padding: const EdgeInsets.all(12),
                            color: Colors.white,
                            icon: const Icon(Icons.replay_10_rounded),
                            onPressed: () => _seekRelative(-10),
                          ),
                        ),
                        const SizedBox(width: 26),
                        Material(
                          color: Colors.black.withValues(alpha: 0.56),
                          shape: CircleBorder(
                            side: BorderSide(
                              color: _kAccent.withValues(alpha: 0.55),
                              width: 1.3,
                            ),
                          ),
                          child: IconButton(
                            iconSize: 44,
                            padding: const EdgeInsets.all(14),
                            color: Colors.white,
                            icon: Icon(
                              playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                            ),
                            onPressed: () {
                              final nextPlaying = !playing;
                              _userPausedPlayback = !nextPlaying;
                              p.playOrPause();
                              _scheduleHideControls();
                            },
                          ),
                        ),
                        const SizedBox(width: 26),
                        Material(
                          color: Colors.black.withValues(alpha: 0.42),
                          shape: const CircleBorder(),
                          child: IconButton(
                            iconSize: 30,
                            padding: const EdgeInsets.all(12),
                            color: Colors.white,
                            icon: const Icon(Icons.forward_10_rounded),
                            onPressed: () => _seekRelative(10),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // Bottom Timeline Bar
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                top: false,
                child: AnimatedOpacity(
                  opacity: _showControls ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 200),
                  child: IgnorePointer(
                    ignoring: !_showControls,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                      child: Row(
                        children: [
                          Text(
                            _formatDuration(displayPosDuration),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Expanded(
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 3.5,
                                thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 6.5,
                                ),
                                activeTrackColor: _kAccent,
                                secondaryActiveTrackColor: Colors.white54,
                                inactiveTrackColor: Colors.white24,
                                thumbColor: _kAccent,
                                overlayColor: _kAccent.withValues(alpha: 0.2),
                              ),
                              child: Slider(
                                value: clampedPosMs,
                                secondaryTrackValue: clampedBufMs,
                                min: 0,
                                max: maxMs,
                                onChangeStart: !hasKnownDuration
                                    ? null
                                    : (_) {
                                        _hideTimer?.cancel();
                                        setState(() => _isSeekingSlider = true);
                                      },
                                onChanged: !hasKnownDuration
                                    ? null
                                    : (v) {
                                        setState(() => _sliderValueMs = v);
                                      },
                                onChangeEnd: !hasKnownDuration
                                    ? null
                                    : (v) async {
                                        await _seekToEffective(
                                          Duration(milliseconds: v.round()),
                                        );
                                        if (mounted) {
                                          setState(
                                            () => _isSeekingSlider = false,
                                          );
                                          _scheduleHideControls();
                                        }
                                      },
                              ),
                            ),
                          ),
                          Text(
                            hasKnownDuration ? _formatDuration(duration) : '--:--',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // Render error card ABOVE the HUD controls so buttons are always clickable
            if (_errorMessage != null)
              Center(
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 420),
                  margin: const EdgeInsets.symmetric(horizontal: 24),
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141724).withValues(alpha: 0.95),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: Colors.redAccent.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const SizedBox(width: 28),
                          const Icon(
                            Icons.error_outline_rounded,
                            color: Colors.redAccent,
                            size: 34,
                          ),
                          IconButton(
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                            icon: const Icon(
                              Icons.close_rounded,
                              color: Colors.white54,
                              size: 20,
                            ),
                            onPressed: () =>
                                setState(() => _errorMessage = null),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _errorMessage!,
                        textAlign: TextAlign.center,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _kAccent,
                              foregroundColor: Colors.black,
                            ),
                            onPressed: _initAndOpen,
                            icon: const Icon(Icons.refresh_rounded, size: 18),
                            label: const Text('Retry'),
                          ),
                          const SizedBox(width: 10),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              side: const BorderSide(color: Colors.white24),
                            ),
                            onPressed:
                                widget.onOpenWebFallback ?? _openExternally,
                            icon: Icon(
                              widget.onOpenWebFallback != null
                                  ? Icons.public_rounded
                                  : Icons.open_in_new_rounded,
                              size: 17,
                            ),
                            label: Text(
                              widget.onOpenWebFallback != null
                                  ? 'Web Player'
                                  : 'Open Link',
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
    );
  }
}

/// Renders the best available video thumbnail (local captured frame first, then
/// cached network artwork) behind the player loader before the first frame renders.
class MkvStreamThumbnailBackdrop extends StatelessWidget {
  final String? thumbnailPath;
  final String? thumbnailUrl;

  const MkvStreamThumbnailBackdrop({
    super.key,
    this.thumbnailPath,
    this.thumbnailUrl,
  });

  Widget _buildNetworkThumbnail() {
    final url = thumbnailUrl?.trim() ?? '';
    if (url.isEmpty) return const SizedBox.shrink();
    return CachedNetworkImage(
      imageUrl: url,
      fit: BoxFit.cover,
      placeholder: (_, _) => const SizedBox.shrink(),
      errorWidget: (_, _, _) => const SizedBox.shrink(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final local = thumbnailPath?.trim() ?? '';
    final Widget imageLayer = (local.isNotEmpty && File(local).existsSync())
        ? Image.file(
            File(local),
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => _buildNetworkThumbnail(),
          )
        : _buildNetworkThumbnail();

    return Stack(
      fit: StackFit.expand,
      children: [
        imageLayer,
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              radius: 1.1,
              colors: [
                Colors.black.withValues(alpha: 0.34),
                Colors.black.withValues(alpha: 0.68),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
