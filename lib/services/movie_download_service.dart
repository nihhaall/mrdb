import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mrdb/home/navs/downloads_page.dart';
import 'package:mrdb/main.dart';
import 'package:mrdb/services/app_update_service.dart';
import 'package:mrdb/services/network_service.dart';
import 'package:mrdb/services/partial_download_proxy_service.dart';
import 'package:mrdb/services/telegram_stream_service.dart';
import 'package:mrdb/widgets/mkv_stream_player_page.dart';
import 'package:share_plus/share_plus.dart';

enum MovieDownloadStatus {
  queued,
  downloading,
  waitingNetwork,
  paused,
  completed,
  failed,
  canceled,
}

class MovieDownloadItem {
  final String id;
  final String title;
  final String fileName;
  final String url;
  final String thumbUrl;
  final String quality;
  final String language;
  final String progressKey;
  final List<int> disabledAudioIndices;
  final MovieDownloadStatus status;
  final int receivedBytes;
  final int contiguousBytes;
  final int totalBytes;
  final double speedBytesPerSec;
  final int activeConnections;
  final String filePath;
  final String contentUri;
  final String partPath;
  final String relativePath;
  final String errorMessage;
  final int createdAt;
  final int updatedAt;

  const MovieDownloadItem({
    required this.id,
    required this.title,
    required this.fileName,
    required this.url,
    this.thumbUrl = '',
    this.quality = '',
    this.language = '',
    this.progressKey = '',
    this.disabledAudioIndices = const [],
    required this.status,
    this.receivedBytes = 0,
    this.contiguousBytes = 0,
    this.totalBytes = 0,
    this.speedBytesPerSec = 0,
    this.activeConnections = 0,
    this.filePath = '',
    this.contentUri = '',
    this.partPath = '',
    this.relativePath = '',
    this.errorMessage = '',
    this.createdAt = 0,
    this.updatedAt = 0,
  });

  bool get isActive =>
      status == MovieDownloadStatus.downloading ||
      status == MovieDownloadStatus.queued ||
      status == MovieDownloadStatus.waitingNetwork;

  bool get isDownloading => status == MovieDownloadStatus.downloading;
  bool get isQueued => status == MovieDownloadStatus.queued;
  bool get isWaitingNetwork => status == MovieDownloadStatus.waitingNetwork;
  bool get isPaused => status == MovieDownloadStatus.paused;
  bool get isCompleted => status == MovieDownloadStatus.completed;
  bool get isFailed => status == MovieDownloadStatus.failed;

  double get progress {
    if (isCompleted) return 1.0;
    if (totalBytes <= 0) return 0.0;
    return (receivedBytes / totalBytes).clamp(0.0, 1.0);
  }

  int get percentage => (progress * 100).round().clamp(0, 100);

  String? get playablePath {
    final fp = filePath.trim();
    if (fp.isNotEmpty && File(fp).existsSync()) return fp;
    final cu = contentUri.trim();
    if (cu.isNotEmpty) return cu;
    return null;
  }

  bool get hasLocalFile {
    final fp = filePath.trim();
    if (fp.isNotEmpty && File(fp).existsSync()) return true;
    return contentUri.trim().isNotEmpty;
  }

  int get watchableBytes {
    if (isCompleted) return totalBytes > 0 ? totalBytes : receivedBytes;
    if (contiguousBytes > 0) return contiguousBytes;
    return 0;
  }

  bool get canWatchPartial {
    if (isCompleted) return hasLocalFile;
    final pp = partPath.trim();
    return pp.isNotEmpty &&
        watchableBytes >= 512 * 1024 &&
        File(pp).existsSync();
  }

  String get etaLabel {
    if (!isDownloading || speedBytesPerSec < 2048 || totalBytes <= receivedBytes) {
      return '';
    }
    final remaining = totalBytes - receivedBytes;
    final secs = (remaining / speedBytesPerSec).round().clamp(1, 86400);
    final hrs = secs ~/ 3600;
    final mins = (secs % 3600) ~/ 60;
    final remSecs = secs % 60;
    if (hrs > 0) return '${hrs}h ${mins}m left';
    if (mins > 0) return '${mins}m ${remSecs}s left';
    return '${remSecs}s left';
  }

  factory MovieDownloadItem.fromJson(Map<String, dynamic> json) {
    final rawStatus = (json['status'] ?? '').toString().trim().toLowerCase();
    final status = switch (rawStatus) {
      'downloading' => MovieDownloadStatus.downloading,
      'queued' => MovieDownloadStatus.queued,
      'waiting_network' => MovieDownloadStatus.waitingNetwork,
      'paused' => MovieDownloadStatus.paused,
      'completed' => MovieDownloadStatus.completed,
      'failed' => MovieDownloadStatus.failed,
      'canceled' => MovieDownloadStatus.canceled,
      _ => MovieDownloadStatus.paused,
    };
    final disabledRaw = json['disabledAudioIndices'];
    final disabled = <int>[];
    if (disabledRaw is List) {
      for (final x in disabledRaw) {
        final v = x is int ? x : int.tryParse('$x');
        if (v != null) disabled.add(v);
      }
    }
    return MovieDownloadItem(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? 'Movie').toString(),
      fileName: (json['fileName'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
      thumbUrl: (json['thumbUrl'] ?? '').toString(),
      quality: (json['quality'] ?? '').toString(),
      language: (json['language'] ?? '').toString(),
      progressKey: (json['progressKey'] ?? '').toString(),
      disabledAudioIndices: disabled,
      status: status,
      receivedBytes: (json['receivedBytes'] as num?)?.toInt() ?? 0,
      contiguousBytes: (json['contiguousBytes'] as num?)?.toInt() ?? 0,
      totalBytes: (json['totalBytes'] as num?)?.toInt() ?? 0,
      speedBytesPerSec: (json['speedBytesPerSec'] as num?)?.toDouble() ?? 0.0,
      activeConnections: (json['activeConnections'] as num?)?.toInt() ?? 0,
      filePath: (json['filePath'] ?? '').toString(),
      contentUri: (json['contentUri'] ?? '').toString(),
      partPath: (json['partPath'] ?? '').toString(),
      relativePath: (json['relativePath'] ?? '').toString(),
      errorMessage: (json['errorMessage'] ?? '').toString(),
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class MovieDownloadStartResult {
  final bool started;
  final bool alreadyCompleted;
  final bool alreadyActive;
  final String message;

  const MovieDownloadStartResult({
    this.started = false,
    this.alreadyCompleted = false,
    this.alreadyActive = false,
    required this.message,
  });
}

/// Manages background Android movie downloads saved into `Downloads/MRDb`.
///
/// Downloads run inside Android's [MovieDownloadService] foreground service so
/// they continue uninterrupted with live status-bar progress even if the user
/// closes MRDb.
class MovieDownloadService extends ChangeNotifier {
  MovieDownloadService._();
  static final MovieDownloadService instance = MovieDownloadService._();

  static const MethodChannel _channel = MethodChannel(
    'com.mrdb.flit/movie_downloads',
  );
  static const EventChannel _eventsChannel = EventChannel(
    'com.mrdb.flit/movie_downloads_events',
  );

  bool _initialized = false;
  bool isDownloadsPageOpen = false;
  List<MovieDownloadItem> _items = const [];
  StreamSubscription<dynamic>? _eventSub;

  List<MovieDownloadItem> get items => _items;

  @visibleForTesting
  void replaceItemsForTest(List<MovieDownloadItem> items) {
    _items = List<MovieDownloadItem>.unmodifiable(items);
    notifyListeners();
  }

  List<MovieDownloadItem> get activeAndPendingItems =>
      _items.where((i) => !i.isCompleted).toList(growable: false);

  List<MovieDownloadItem> get completedItems =>
      _items.where((i) => i.isCompleted).toList(growable: false);

  int get activeCount => _items.where((i) => i.isActive).length;

  int get totalBytesStored => completedItems.fold<int>(
        0,
        (sum, item) => sum + (item.totalBytes > 0 ? item.totalBytes : item.receivedBytes),
      );

  static String canonicalIdForUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return '';
    return 'url_${trimmed.hashCode.toUnsigned(32).toRadixString(16)}';
  }

  static String canonicalIdForVideo(TelegramVideoItem item) {
    final key = TelegramStreamService.progressKeyFor(item).trim();
    if (key.isEmpty) return canonicalIdForUrl(item.streamUrl);
    final sanitized = key.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return sanitized.length <= 64
        ? sanitized
        : 'vid_${key.hashCode.toUnsigned(32).toRadixString(16)}';
  }

  MovieDownloadItem? findById(String id) {
    final cleanId = id.trim();
    if (cleanId.isEmpty) return null;
    for (final dl in _items) {
      if (dl.id == cleanId) return dl;
    }
    return null;
  }

  MovieDownloadItem? findForVideo(TelegramVideoItem item) {
    final vidId = canonicalIdForVideo(item);
    final url = item.streamUrl.trim();
    final key = TelegramStreamService.progressKeyFor(item).trim();
    for (final dl in _items) {
      if (dl.id == vidId) return dl;
      if (key.isNotEmpty && dl.progressKey == key) return dl;
      if (url.isNotEmpty && dl.url == url) return dl;
    }
    return null;
  }

  MovieDownloadItem? findByUrlOrKey({String? url, String? progressKey}) {
    final cleanUrl = (url ?? '').trim();
    final cleanKey = (progressKey ?? '').trim();
    for (final dl in _items) {
      if (cleanKey.isNotEmpty && dl.progressKey == cleanKey) return dl;
      if (cleanUrl.isNotEmpty && dl.url == cleanUrl) return dl;
    }
    return null;
  }

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    if (!Platform.isAndroid) return;

    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openDownloads') {
        openDownloadsPage();
      }
    });

    await refresh();

    try {
      _eventSub = _eventsChannel.receiveBroadcastStream().listen(
        (event) {
          if (event is String) {
            _applyJsonPayload(event);
          }
        },
        onError: (_) {},
      );
    } catch (_) {}

    try {
      final shouldOpen =
          await _channel.invokeMethod<bool>('consumePendingOpenDownloads') ??
              false;
      if (shouldOpen) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          openDownloadsPage();
        });
      }
    } catch (_) {}
  }

  void openDownloadsPage() {
    if (isDownloadsPageOpen) return;
    final nav = mrdbNavigatorKey.currentState;
    if (nav == null) return;
    nav.push(
      MaterialPageRoute(builder: (_) => const DownloadsPage()),
    );
  }

  Future<void> refresh() async {
    if (!Platform.isAndroid) return;
    try {
      final raw = await _channel.invokeMethod<String>('getDownloads');
      if (raw != null) _applyJsonPayload(raw);
    } catch (_) {}
  }

  void _applyJsonPayload(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      final parsed = decoded
          .whereType<Map>()
          .map((m) => MovieDownloadItem.fromJson(Map<String, dynamic>.from(m)))
          .where((e) => e.id.isNotEmpty)
          .toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      _items = parsed;
      notifyListeners();
    } catch (_) {}
  }

  Future<MovieDownloadStartResult> startVideoDownload(
    TelegramVideoItem item, {
    String? customTitle,
    String? fallbackThumbUrl,
  }) async {
    final displayTitle = (customTitle?.trim().isNotEmpty == true)
        ? customTitle!.trim()
        : (item.metadataEdited && item.title.trim().isNotEmpty
            ? item.title.trim()
            : TelegramStreamService.cleanSearchTitle(item.fileName));
    final thumb = (item.thumbUrl?.trim().isNotEmpty == true)
        ? item.thumbUrl!.trim()
        : (fallbackThumbUrl?.trim() ?? '');

    return startUrlDownload(
      id: canonicalIdForVideo(item),
      title: displayTitle.isNotEmpty ? displayTitle : item.fileName,
      fileName: item.fileName,
      url: item.streamUrl,
      thumbUrl: thumb,
      quality: item.formatBadge,
      language: item.language ?? '',
      progressKey: TelegramStreamService.progressKeyFor(item),
      disabledAudioIndices: item.disabledAudioIndices,
      totalBytes: item.fileSize,
    );
  }

  Future<MovieDownloadStartResult> startUrlDownload({
    required String id,
    required String title,
    required String fileName,
    required String url,
    String thumbUrl = '',
    String quality = '',
    String language = '',
    String progressKey = '',
    List<int> disabledAudioIndices = const [],
    int totalBytes = 0,
  }) async {
    if (!Platform.isAndroid) {
      return const MovieDownloadStartResult(
        message: 'Background movie downloads are supported on Android.',
      );
    }

    final cleanUrl = url.trim();
    if (!cleanUrl.startsWith('http://') && !cleanUrl.startsWith('https://')) {
      return const MovieDownloadStartResult(
        message: 'This video is already a local file or invalid URL.',
      );
    }

    if (!await NetworkService.instance.hasInternet(forceRefresh: true)) {
      return const MovieDownloadStartResult(
        message: 'No internet connection to start download.',
      );
    }

    await refresh();
    final existing = findByUrlOrKey(url: cleanUrl, progressKey: progressKey) ??
        _items.cast<MovieDownloadItem?>().firstWhere(
              (e) => e?.id == id,
              orElse: () => null,
            );
    if (existing != null) {
      if (existing.isCompleted && existing.hasLocalFile) {
        return MovieDownloadStartResult(
          alreadyCompleted: true,
          message: '${existing.title} is already downloaded in Downloads/MRDb',
        );
      }
      if (existing.isActive) {
        return MovieDownloadStartResult(
          alreadyActive: true,
          message: '${existing.title} is already downloading in background',
        );
      }
      if (existing.isPaused || existing.isFailed) {
        await resume(existing.id);
        return MovieDownloadStartResult(
          started: true,
          message: 'Resuming ${existing.title} in background',
        );
      }
    }

    try {
      final permitted =
          await _channel.invokeMethod<bool>('requestDownloadPermissions') ??
              true;
      if (!permitted) {
        return const MovieDownloadStartResult(
          message: 'Storage permission is required to save movies to Downloads/MRDb.',
        );
      }
    } catch (_) {}

    final payload = jsonEncode({
      'id': id.isNotEmpty ? id : canonicalIdForUrl(cleanUrl),
      'title': title.trim().isNotEmpty ? title.trim() : 'Movie',
      'fileName': fileName.trim(),
      'url': cleanUrl,
      'thumbUrl': thumbUrl.trim(),
      'quality': quality.trim(),
      'language': language.trim(),
      'progressKey': progressKey.trim(),
      'disabledAudioIndices': disabledAudioIndices,
      'totalBytes': totalBytes,
    });

    try {
      await _channel.invokeMethod('enqueueDownload', {'payload': payload});
      await refresh();
      return MovieDownloadStartResult(
        started: true,
        message: 'Downloading "${title.trim()}" to Downloads/MRDb',
      );
    } catch (e) {
      return MovieDownloadStartResult(
        message: 'Could not start download: $e',
      );
    }
  }

  Future<void> pause(String id) async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod('pauseDownload', {'id': id});
  }

  Future<void> resume(String id) async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod('resumeDownload', {'id': id});
  }

  Future<void> retry(String id) async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod('retryDownload', {'id': id});
  }

  Future<void> cancel(String id) async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod('cancelDownload', {'id': id});
  }

  Future<void> delete(String id, {bool deleteFile = true}) async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod('deleteDownload', {
      'id': id,
      'deleteFile': deleteFile,
    });
    await refresh();
  }

  Future<void> clearFailed() async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod('clearFinished');
    await refresh();
  }

  Future<void> pauseAllActive() async {
    for (final item in activeAndPendingItems.where((i) => i.isActive)) {
      await pause(item.id);
    }
  }

  Future<void> resumeAllPaused() async {
    for (final item
        in activeAndPendingItems.where((i) => i.isPaused || i.isFailed)) {
      await resume(item.id);
    }
  }

  Future<void> openOfflinePlayer(
    BuildContext context,
    MovieDownloadItem item,
  ) async {
    final path = item.playablePath;
    if (path == null || path.isEmpty) {
      ScaffoldMessenger.maybeOf(context)
        ?..clearSnackBars()
        ..showSnackBar(
          const SnackBar(
            content: Text('Downloaded file was moved or deleted from Downloads/MRDb.'),
          ),
        );
      return;
    }

    Duration? startAt;
    if (item.progressKey.isNotEmpty) {
      final allProgress = await TelegramStreamService.instance.getAllWatchProgress();
      final prog = allProgress[item.progressKey];
      if (prog != null && prog.canResume) {
        startAt = Duration(milliseconds: prog.positionMs);
      }
    }

    if (!context.mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => MkvStreamPlayerPage(
          title: item.title,
          streamUrl: path,
          formatLabel: item.quality.isNotEmpty ? item.quality : 'OFFLINE',
          progressKey: item.progressKey.isNotEmpty ? item.progressKey : item.id,
          initialPosition: startAt,
          thumbnailUrl: item.thumbUrl.isNotEmpty ? item.thumbUrl : null,
          disabledAudioIndices: item.disabledAudioIndices,
        ),
      ),
    );
  }

  /// Plays the sequential downloaded prefix (`0 .. contiguousBytes`) of an
  /// in-progress or paused movie via [PartialDownloadProxyService].
  Future<void> openPartialPlayer(
    BuildContext context,
    MovieDownloadItem item,
  ) async {
    if (item.isCompleted && item.hasLocalFile) {
      return openOfflinePlayer(context, item);
    }
    if (!item.canWatchPartial) {
      ScaffoldMessenger.maybeOf(context)
        ?..clearSnackBars()
        ..showSnackBar(
          const SnackBar(
            content: Text(
              'Still buffering the start of the video. Wait a few seconds and try again.',
            ),
          ),
        );
      return;
    }

    final proxyUrl = await PartialDownloadProxyService.instance
        .registerDownloadUrl(item);

    Duration? startAt;
    final pKey = item.progressKey.isNotEmpty ? item.progressKey : item.id;
    final allProgress =
        await TelegramStreamService.instance.getAllWatchProgress();
    final prog = allProgress[pKey];
    if (prog != null && prog.canResume) {
      startAt = Duration(milliseconds: prog.positionMs);
    }

    if (!context.mounted) return;
    final badge = item.totalBytes > 0
        ? 'PARTIAL • ${item.percentage}%'
        : 'PARTIAL';
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => MkvStreamPlayerPage(
          title: item.title,
          streamUrl: proxyUrl,
          formatLabel: badge,
          progressKey: pKey,
          initialPosition: startAt,
          thumbnailUrl: item.thumbUrl.isNotEmpty ? item.thumbUrl : null,
          disabledAudioIndices: item.disabledAudioIndices,
          bypassLocalProxy: true,
          allowDownload: false,
        ),
      ),
    );
  }

  Future<bool> shareDownloadedMovie(MovieDownloadItem item) async {
    final fp = item.filePath.trim();
    if (fp.isEmpty || !File(fp).existsSync()) return false;
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(fp)],
        text: item.title,
      ),
    );
    return true;
  }

  static String formatBytes(int bytes) => AppUpdateState.formatBytes(bytes);

  @override
  void dispose() {
    _eventSub?.cancel();
    super.dispose();
  }
}
