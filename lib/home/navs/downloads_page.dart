import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mrdb/services/app_theme_service.dart';
import 'package:mrdb/services/movie_download_service.dart';
import 'package:mrdb/services/telegram_stream_service.dart';

enum _DownloadFilter { all, active, offline }

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({super.key});

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> {
  final MovieDownloadService _svc = MovieDownloadService.instance;
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  _DownloadFilter _filter = _DownloadFilter.all;
  Map<String, VideoWatchProgress> _watchProgress = const {};

  @override
  void initState() {
    super.initState();
    _svc.isDownloadsPageOpen = true;
    _svc.refresh();
    _loadWatchProgress();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _svc.isDownloadsPageOpen = false;
    super.dispose();
  }

  Future<void> _loadWatchProgress() async {
    try {
      final map = await TelegramStreamService.instance.getAllWatchProgress();
      if (!mounted) return;
      setState(() => _watchProgress = map);
    } catch (_) {}
  }

  bool _matchesSearch(MovieDownloadItem item, String query) {
    if (query.isEmpty) return true;
    return item.title.toLowerCase().contains(query) ||
        item.fileName.toLowerCase().contains(query) ||
        item.quality.toLowerCase().contains(query) ||
        item.language.toLowerCase().contains(query);
  }

  void _showSnack(String msg, {bool isError = false}) {
    if (!mounted) return;
    final palette = AppPalette.of(context);
    ScaffoldMessenger.maybeOf(context)
      ?..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: palette.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: (isError ? palette.danger : palette.accent)
                  .withValues(alpha: 0.45),
            ),
          ),
          content: Text(
            msg,
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      );
  }

  Future<void> _confirmDelete(MovieDownloadItem item) async {
    final palette = AppPalette.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: palette.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: palette.border),
        ),
        title: Text(
          'Delete Download?',
          style: TextStyle(
            color: palette.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.w800,
          ),
        ),
        content: Text(
          item.isCompleted
              ? 'Delete "${item.title}" from Downloads/MRDb on your device?'
              : 'Cancel and remove "${item.title}"?',
          style: TextStyle(color: palette.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Keep', style: TextStyle(color: palette.textSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: palette.danger,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Delete',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _svc.delete(item.id, deleteFile: true);
    _showSnack('Removed "${item.title}"');
  }

  Future<void> _watchPartial(MovieDownloadItem item) async {
    HapticFeedback.lightImpact();
    await _svc.openPartialPlayer(context, item);
    await _loadWatchProgress();
  }

  Future<void> _watchCompleted(MovieDownloadItem item) async {
    HapticFeedback.lightImpact();
    await _svc.openOfflinePlayer(context, item);
    await _loadWatchProgress();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Scaffold(
      backgroundColor: palette.bg,
      appBar: AppBar(
        backgroundColor: palette.bg,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        iconTheme: IconThemeData(color: palette.textPrimary),
        title: Text(
          'Downloads',
          style: TextStyle(
            color: palette.textPrimary,
            fontSize: 21,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.3,
          ),
        ),
        actions: [
          ListenableBuilder(
            listenable: _svc,
            builder: (context, _) {
              final hasActive = _svc.activeCount > 0;
              final hasPaused = _svc.activeAndPendingItems.any(
                (i) => i.isPaused || i.isFailed,
              );
              final hasFailed = _svc.activeAndPendingItems.any(
                (i) => i.isFailed,
              );
              if (!hasActive && !hasPaused && !hasFailed) {
                return const SizedBox.shrink();
              }
              return PopupMenuButton<String>(
                color: palette.surface,
                icon: Icon(Icons.more_vert_rounded, color: palette.textPrimary),
                onSelected: (val) async {
                  if (val == 'pause_all') {
                    await _svc.pauseAllActive();
                  } else if (val == 'resume_all') {
                    await _svc.resumeAllPaused();
                  } else if (val == 'clear_failed') {
                    await _svc.clearFailed();
                  }
                },
                itemBuilder: (_) => [
                  if (hasActive)
                    PopupMenuItem(
                      value: 'pause_all',
                      child: Text(
                        'Pause All',
                        style: TextStyle(color: palette.textPrimary),
                      ),
                    ),
                  if (hasPaused)
                    PopupMenuItem(
                      value: 'resume_all',
                      child: Text(
                        'Resume All',
                        style: TextStyle(color: palette.accent),
                      ),
                    ),
                  if (hasFailed)
                    PopupMenuItem(
                      value: 'clear_failed',
                      child: Text(
                        'Clear Failed',
                        style: TextStyle(color: palette.danger),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: _svc,
        builder: (context, _) {
          final allActive = _svc.activeAndPendingItems;
          final allCompleted = _svc.completedItems;
          final hasAnyDownloads =
              allActive.isNotEmpty || allCompleted.isNotEmpty;
          final q = _searchQuery.trim().toLowerCase();

          final showActiveSection = _filter != _DownloadFilter.offline;
          final showOfflineSection = _filter != _DownloadFilter.active;

          final active = showActiveSection
              ? allActive
                    .where((item) => _matchesSearch(item, q))
                    .toList(growable: false)
              : const <MovieDownloadItem>[];
          final completed = showOfflineSection
              ? allCompleted
                    .where((item) => _matchesSearch(item, q))
                    .toList(growable: false)
              : const <MovieDownloadItem>[];
          final noResults = active.isEmpty && completed.isEmpty;

          return RefreshIndicator(
            color: palette.accent,
            backgroundColor: palette.surface,
            onRefresh: () async {
              await _svc.refresh();
              await _loadWatchProgress();
            },
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 36),
              children: [
                if (hasAnyDownloads) ...[
                  _buildSummaryStrip(allActive, allCompleted, palette),
                  const SizedBox(height: 12),
                  _buildSearchBar(palette),
                  const SizedBox(height: 10),
                  _buildFilterRow(
                    palette,
                    totalCount: allActive.length + allCompleted.length,
                    activeCount: allActive.length,
                    offlineCount: allCompleted.length,
                  ),
                  const SizedBox(height: 16),
                ],
                if (!hasAnyDownloads)
                  _buildEmptyState(palette)
                else if (noResults)
                  _buildNoSearchResultsState(palette)
                else ...[
                  if (active.isNotEmpty) ...[
                    _buildSectionTitle(
                      'In Progress',
                      count: active.length,
                      color: palette.telegramBlue,
                      palette: palette,
                    ),
                    const SizedBox(height: 10),
                    for (final item in active) ...[
                      _buildActiveCard(item, palette),
                      const SizedBox(height: 10),
                    ],
                    const SizedBox(height: 12),
                  ],
                  if (completed.isNotEmpty) ...[
                    _buildSectionTitle(
                      'Saved Offline',
                      count: completed.length,
                      color: palette.accent,
                      palette: palette,
                    ),
                    const SizedBox(height: 10),
                    for (final item in completed) ...[
                      _buildCompletedCard(item, palette),
                      const SizedBox(height: 10),
                    ],
                  ],
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildSummaryStrip(
    List<MovieDownloadItem> active,
    List<MovieDownloadItem> completed,
    AppPalette palette,
  ) {
    final runningCount = active.where((i) => i.isDownloading).length;
    final totalSpeed = active
        .where((i) => i.isDownloading)
        .fold<double>(0.0, (sum, i) => sum + i.speedBytesPerSec);
    final usedBytes = _svc.totalBytesStored +
        active.fold<int>(0, (sum, i) => sum + i.receivedBytes);

    final statusTitle = runningCount > 0
        ? '$runningCount active • ${MovieDownloadService.formatBytes(totalSpeed.round())}/s'
        : '${completed.length} saved offline';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            (runningCount > 0 ? palette.telegramBlue : palette.accent)
                .withValues(alpha: 0.12),
            palette.surface,
          ],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: (runningCount > 0 ? palette.telegramBlue : palette.accent)
              .withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: (runningCount > 0 ? palette.telegramBlue : palette.accent)
                  .withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(
              runningCount > 0
                  ? Icons.downloading_rounded
                  : Icons.folder_copy_rounded,
              color: runningCount > 0 ? palette.telegramBlue : palette.accent,
              size: 20,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  statusTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${MovieDownloadService.formatBytes(usedBytes)} in Downloads/MRDb',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.textSecondary,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
          if (active.any((i) => i.canWatchPartial))
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: palette.accent.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                'Watch Early',
                style: TextStyle(
                  color: palette.accent,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildFilterRow(
    AppPalette palette, {
    required int totalCount,
    required int activeCount,
    required int offlineCount,
  }) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          _filterPill(
            palette: palette,
            label: 'All ($totalCount)',
            selected: _filter == _DownloadFilter.all,
            accent: palette.accent,
            onTap: () => setState(() => _filter = _DownloadFilter.all),
          ),
          const SizedBox(width: 8),
          _filterPill(
            palette: palette,
            label: 'In Progress ($activeCount)',
            selected: _filter == _DownloadFilter.active,
            accent: palette.telegramBlue,
            onTap: () => setState(() => _filter = _DownloadFilter.active),
          ),
          const SizedBox(width: 8),
          _filterPill(
            palette: palette,
            label: 'Offline ($offlineCount)',
            selected: _filter == _DownloadFilter.offline,
            accent: palette.accent,
            onTap: () => setState(() => _filter = _DownloadFilter.offline),
          ),
        ],
      ),
    );
  }

  Widget _filterPill({
    required AppPalette palette,
    required String label,
    required bool selected,
    required VoidCallback onTap,
    required Color accent,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(99),
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? accent.withValues(alpha: 0.16) : palette.surface,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
            color: selected ? accent.withValues(alpha: 0.55) : palette.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? accent : palette.textSecondary,
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _buildSearchBar(AppPalette palette) {
    return Container(
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: _searchQuery.isNotEmpty
              ? palette.accent.withValues(alpha: 0.45)
              : palette.border,
        ),
      ),
      child: TextField(
        controller: _searchController,
        onChanged: (val) => setState(() => _searchQuery = val),
        style: TextStyle(color: palette.textPrimary, fontSize: 13.5),
        decoration: InputDecoration(
          hintText: 'Search downloads by title, quality, language...',
          hintStyle: TextStyle(color: palette.textSecondary, fontSize: 12.5),
          prefixIcon: Icon(
            Icons.search_rounded,
            color: palette.textSecondary,
            size: 20,
          ),
          suffixIcon: _searchQuery.isNotEmpty
              ? IconButton(
                  tooltip: 'Clear search',
                  onPressed: () {
                    _searchController.clear();
                    setState(() => _searchQuery = '');
                  },
                  icon: Icon(
                    Icons.close_rounded,
                    color: palette.textSecondary,
                    size: 18,
                  ),
                )
              : null,
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 12,
          ),
        ),
      ),
    );
  }

  Widget _buildNoSearchResultsState(AppPalette palette) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 38),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        children: [
          Icon(
            Icons.search_off_rounded,
            color: palette.textSecondary,
            size: 36,
          ),
          const SizedBox(height: 12),
          Text(
            _searchQuery.trim().isNotEmpty
                ? 'No downloads matching "${_searchQuery.trim()}"'
                : 'No items in this view',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: () {
              _searchController.clear();
              setState(() {
                _searchQuery = '';
                _filter = _DownloadFilter.all;
              });
            },
            child: Text(
              'Show All Downloads',
              style: TextStyle(
                color: palette.accent,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  static String _formatRemainingLabel(VideoWatchProgress prog) {
    if (prog.durationMs > prog.positionMs) {
      final remSecs = ((prog.durationMs - prog.positionMs) / 1000).round();
      final mins = (remSecs / 60).ceil();
      return '${mins}m left';
    }
    final watchedMins = (prog.positionMs / 60000).floor();
    return watchedMins > 0 ? 'Watched ${watchedMins}m' : 'Resume available';
  }

  Widget _buildSectionTitle(
    String title, {
    required int count,
    required Color color,
    required AppPalette palette,
  }) {
    return Row(
      children: [
        Container(
          width: 4,
          height: 15,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(4),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 14.5,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(99),
          ),
          child: Text(
            '$count',
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildThumbnail(
    MovieDownloadItem item,
    AppPalette palette, {
    bool completed = false,
    bool showPlayOverlay = false,
    VoidCallback? onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          width: 70,
          height: 94,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (item.thumbUrl.isNotEmpty)
                CachedNetworkImage(
                  imageUrl: item.thumbUrl,
                  fit: BoxFit.cover,
                  errorWidget: (_, _, _) => _thumbPlaceholder(palette),
                )
              else
                _thumbPlaceholder(palette),
              if (showPlayOverlay) ...[
                Container(
                  color: Colors.black.withValues(alpha: 0.34),
                ),
                Center(
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.65),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: palette.accent.withValues(alpha: 0.8),
                        width: 1.2,
                      ),
                    ),
                    child: const Icon(
                      Icons.play_arrow_rounded,
                      color: Colors.white,
                      size: 19,
                    ),
                  ),
                ),
              ],
              if (completed)
                Positioned(
                  right: 4,
                  bottom: 4,
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: palette.accent,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.download_done_rounded,
                      color: palette.accentForeground,
                      size: 11,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _thumbPlaceholder(AppPalette palette) {
    return Container(
      color: palette.surfaceElevated,
      child: Icon(Icons.movie_rounded, color: palette.textMuted, size: 28),
    );
  }

  Widget _buildActiveCard(MovieDownloadItem item, AppPalette palette) {
    final isDownloading = item.isDownloading;
    final isQueued = item.isQueued;
    final isWaitingNet = item.isWaitingNetwork;
    final isFailed = item.isFailed;
    final canWatchPartial = item.canWatchPartial;
    final readyBytes = item.watchableBytes;

    final statusColor = isFailed
        ? palette.danger
        : (isDownloading ? palette.telegramBlue : palette.warning);
    final statusLabel = switch (item.status) {
      MovieDownloadStatus.downloading =>
        item.totalBytes > 0
            ? 'Downloading • ${item.percentage}%'
            : 'Downloading',
      MovieDownloadStatus.queued => 'Queued',
      MovieDownloadStatus.waitingNetwork =>
        item.totalBytes > 0
            ? 'Waiting Internet • ${item.percentage}%'
            : 'Waiting Internet',
      MovieDownloadStatus.paused =>
        item.totalBytes > 0 ? 'Paused • ${item.percentage}%' : 'Paused',
      MovieDownloadStatus.failed => 'Failed',
      _ => 'Stopped',
    };

    final bytesLine = isWaitingNet
        ? 'Auto-resumes when internet returns • ${MovieDownloadService.formatBytes(item.receivedBytes)}'
        : (item.totalBytes > 0
              ? '${MovieDownloadService.formatBytes(item.receivedBytes)} / ${MovieDownloadService.formatBytes(item.totalBytes)}'
              : (item.receivedBytes > 0
                    ? '${MovieDownloadService.formatBytes(item.receivedBytes)} downloaded'
                    : 'Connecting...'));

    final speedStr = isDownloading && item.speedBytesPerSec > 512
        ? ' • ${MovieDownloadService.formatBytes(item.speedBytesPerSec.round())}/s'
        : '';
    final etaStr = item.etaLabel.isNotEmpty ? ' • ${item.etaLabel}' : '';

    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: canWatchPartial
              ? palette.accent.withValues(alpha: 0.32)
              : statusColor.withValues(alpha: 0.32),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildThumbnail(
            item,
            palette,
            showPlayOverlay: canWatchPartial,
            onTap: canWatchPartial ? () => _watchPartial(item) : null,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        statusLabel,
                        style: TextStyle(
                          color: statusColor,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    if (isDownloading && item.activeConnections > 1)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: palette.accent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '${item.activeConnections}x Turbo',
                          style: TextStyle(
                            color: palette.accent,
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    if (item.quality.isNotEmpty)
                      Text(
                        item.quality,
                        style: TextStyle(
                          color: palette.textSecondary,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: isQueued || (isDownloading && item.totalBytes <= 0)
                        ? null
                        : item.progress,
                    minHeight: 5.5,
                    backgroundColor: palette.surfaceElevated,
                    valueColor: AlwaysStoppedAnimation<Color>(statusColor),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  isFailed && item.errorMessage.isNotEmpty
                      ? item.errorMessage
                      : '$bytesLine$speedStr$etaStr',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isFailed ? palette.danger : palette.textSecondary,
                    fontSize: 11.2,
                  ),
                ),
                if (canWatchPartial) ...[
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      Icon(
                        Icons.play_circle_outline_rounded,
                        color: palette.accent,
                        size: 13.5,
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          'Ready from start: ${MovieDownloadService.formatBytes(readyBytes)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.accent,
                            fontSize: 11.2,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ] else if (isDownloading && item.partPath.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  Text(
                    'Buffering start segments to watch early...',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.textSecondary,
                      fontSize: 11,
                    ),
                  ),
                ],
                const SizedBox(height: 9),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (canWatchPartial)
                      _actionChip(
                        palette: palette,
                        icon: Icons.play_arrow_rounded,
                        label: 'Watch Downloaded',
                        color: palette.accent,
                        filled: true,
                        onTap: () => _watchPartial(item),
                      ),
                    if (item.isActive)
                      _actionChip(
                        palette: palette,
                        icon: Icons.pause_rounded,
                        label: 'Pause',
                        color: palette.warning,
                        onTap: () {
                          HapticFeedback.lightImpact();
                          _svc.pause(item.id);
                        },
                      )
                    else
                      _actionChip(
                        palette: palette,
                        icon: isFailed
                            ? Icons.refresh_rounded
                            : Icons.play_arrow_rounded,
                        label: isFailed ? 'Retry' : 'Resume',
                        color: palette.telegramBlue,
                        onTap: () {
                          HapticFeedback.lightImpact();
                          if (isFailed) {
                            _svc.retry(item.id);
                          } else {
                            _svc.resume(item.id);
                          }
                        },
                      ),
                    _actionChip(
                      palette: palette,
                      icon: Icons.close_rounded,
                      label: 'Cancel',
                      color: palette.danger,
                      onTap: () {
                        HapticFeedback.lightImpact();
                        _confirmDelete(item);
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompletedCard(MovieDownloadItem item, AppPalette palette) {
    final sizeBytes =
        item.totalBytes > 0 ? item.totalBytes : item.receivedBytes;
    final hasFile = item.hasLocalFile;
    final pKey = item.progressKey.isNotEmpty ? item.progressKey : item.id;
    final prog = _watchProgress[pKey];
    final showResumeBar = prog != null && prog.canResume;

    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () => _watchCompleted(item),
      child: Container(
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: hasFile
                ? palette.accent.withValues(alpha: 0.28)
                : palette.danger.withValues(alpha: 0.35),
          ),
        ),
        child: Row(
          children: [
            _buildThumbnail(
              item,
              palette,
              completed: hasFile,
              showPlayOverlay: hasFile,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      height: 1.2,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      if (item.quality.isNotEmpty)
                        _metaTag(item.quality, color: palette.accent),
                      if (item.language.isNotEmpty)
                        _metaTag(item.language, color: palette.telegramBlue),
                      if (sizeBytes > 0)
                        _metaTag(
                          MovieDownloadService.formatBytes(sizeBytes),
                          color: palette.textSecondary,
                        ),
                    ],
                  ),
                  if (showResumeBar) ...[
                    const SizedBox(height: 7),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: LinearProgressIndicator(
                        value: prog.fraction,
                        minHeight: 3.5,
                        backgroundColor: palette.surfaceElevated,
                        valueColor:
                            AlwaysStoppedAnimation<Color>(palette.accent),
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      _formatRemainingLabel(prog),
                      style: TextStyle(
                        color: palette.accent,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ] else ...[
                    const SizedBox(height: 6),
                    Text(
                      hasFile
                          ? 'Saved offline • Downloads/MRDb'
                          : 'File missing from Downloads/MRDb',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: hasFile ? palette.textSecondary : palette.danger,
                        fontSize: 11,
                      ),
                    ),
                  ],
                  const SizedBox(height: 9),
                  Row(
                    children: [
                      _actionChip(
                        palette: palette,
                        icon: Icons.play_arrow_rounded,
                        label: showResumeBar ? 'Resume' : 'Watch',
                        color: palette.accent,
                        filled: true,
                        onTap: () => _watchCompleted(item),
                      ),
                      const SizedBox(width: 8),
                      _actionChip(
                        palette: palette,
                        icon: Icons.share_rounded,
                        label: 'Share',
                        color: palette.textPrimary,
                        onTap: () async {
                          HapticFeedback.lightImpact();
                          final ok = await _svc.shareDownloadedMovie(item);
                          if (!ok) {
                            _showSnack(
                              'File not found on storage.',
                              isError: true,
                            );
                          }
                        },
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: 'Delete Movie',
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                        padding: EdgeInsets.zero,
                        onPressed: () => _confirmDelete(item),
                        icon: Icon(
                          Icons.delete_outline_rounded,
                          color: palette.danger,
                          size: 19,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _metaTag(String text, {required Color color}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 10.2,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _actionChip({
    required AppPalette palette,
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
    bool filled = false,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: filled ? color : color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(10),
          border: filled
              ? null
              : Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 15,
              color: filled ? palette.accentForeground : color,
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: filled ? palette.accentForeground : color,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(AppPalette palette) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 46),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: palette.accent.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.download_for_offline_rounded,
              color: palette.accent,
              size: 40,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'No Downloaded Movies Yet',
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Download any movie to watch offline — you can even start watching the downloaded part before the full file finishes.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: palette.textSecondary,
              fontSize: 12.5,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}
