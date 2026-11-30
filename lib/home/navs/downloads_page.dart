import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mrdb/services/movie_download_service.dart';

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({super.key});

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> {
  static const Color _kBgColor = Color(0xFF000000);
  static const Color _kCardBg = Color(0xFF10131C);
  static const Color _kSurfaceLight = Color(0xFF171C2A);
  static const Color _kCardBorder = Color(0xFF1E2434);
  static const Color _kAccent = Color(0xFF00E5A0);
  static const Color _kAccentCyan = Color(0xFF00B0FF);
  static const Color _kGold = Color(0xFFF5C451);
  static const Color _kDanger = Color(0xFFFF6B6B);
  static const Color _kTextPrimary = Color(0xFFF5F7FA);
  static const Color _kTextSecondary = Color(0xFF8E97AB);

  final MovieDownloadService _svc = MovieDownloadService.instance;
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _svc.isDownloadsPageOpen = true;
    _svc.refresh();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _svc.isDownloadsPageOpen = false;
    super.dispose();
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
    ScaffoldMessenger.maybeOf(context)
      ?..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: _kSurfaceLight,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: (isError ? _kDanger : _kAccent).withValues(alpha: 0.45),
            ),
          ),
          content: Text(
            msg,
            style: const TextStyle(
              color: _kTextPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      );
  }

  Future<void> _confirmDelete(MovieDownloadItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kCardBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: _kCardBorder),
        ),
        title: const Text(
          'Delete Download?',
          style: TextStyle(
            color: _kTextPrimary,
            fontSize: 16,
            fontWeight: FontWeight.w800,
          ),
        ),
        content: Text(
          item.isCompleted
              ? 'Delete "${item.title}" from Downloads/MRDb on your device?'
              : 'Cancel and remove "${item.title}"?',
          style: const TextStyle(color: _kTextSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep', style: TextStyle(color: _kTextSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: _kDanger,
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _kBgColor,
      appBar: AppBar(
        backgroundColor: _kBgColor,
        elevation: 0,
        iconTheme: const IconThemeData(color: _kTextPrimary),
        title: const Text(
          'Downloads',
          style: TextStyle(
            color: _kTextPrimary,
            fontSize: 19,
            fontWeight: FontWeight.w800,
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
                color: _kCardBg,
                icon: const Icon(Icons.more_vert_rounded, color: _kTextPrimary),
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
                    const PopupMenuItem(
                      value: 'pause_all',
                      child: Text(
                        'Pause All',
                        style: TextStyle(color: _kTextPrimary),
                      ),
                    ),
                  if (hasPaused)
                    const PopupMenuItem(
                      value: 'resume_all',
                      child: Text(
                        'Resume All',
                        style: TextStyle(color: _kAccent),
                      ),
                    ),
                  if (hasFailed)
                    const PopupMenuItem(
                      value: 'clear_failed',
                      child: Text(
                        'Clear Failed',
                        style: TextStyle(color: _kDanger),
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
          final active = allActive
              .where((item) => _matchesSearch(item, q))
              .toList(growable: false);
          final completed = allCompleted
              .where((item) => _matchesSearch(item, q))
              .toList(growable: false);
          final noResults = active.isEmpty && completed.isEmpty;

          return RefreshIndicator(
            color: _kAccent,
            backgroundColor: _kCardBg,
            onRefresh: _svc.refresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
              children: [
                if (hasAnyDownloads) ...[
                  _buildSearchBar(),
                  const SizedBox(height: 14),
                ],
                if (!hasAnyDownloads)
                  _buildEmptyState()
                else if (noResults)
                  _buildNoSearchResultsState()
                else ...[
                  if (active.isNotEmpty) ...[
                    _buildSectionTitle(
                      'In Progress & Queue',
                      count: active.length,
                      color: _kAccentCyan,
                    ),
                    const SizedBox(height: 10),
                    for (final item in active) ...[
                      _buildActiveCard(item),
                      const SizedBox(height: 10),
                    ],
                    const SizedBox(height: 12),
                  ],
                  if (completed.isNotEmpty) ...[
                    _buildSectionTitle(
                      'Offline Movies',
                      count: completed.length,
                      color: _kAccent,
                    ),
                    const SizedBox(height: 10),
                    for (final item in completed) ...[
                      _buildCompletedCard(item),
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

  Widget _buildSearchBar() {
    return Container(
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: _searchQuery.isNotEmpty
              ? _kAccent.withValues(alpha: 0.45)
              : _kCardBorder,
        ),
      ),
      child: TextField(
        controller: _searchController,
        onChanged: (val) => setState(() => _searchQuery = val),
        style: const TextStyle(color: _kTextPrimary, fontSize: 13.5),
        decoration: InputDecoration(
          hintText: 'Search downloads by title, quality, language...',
          hintStyle: const TextStyle(color: _kTextSecondary, fontSize: 12.5),
          prefixIcon: const Icon(
            Icons.search_rounded,
            color: _kTextSecondary,
            size: 20,
          ),
          suffixIcon: _searchQuery.isNotEmpty
              ? IconButton(
                  tooltip: 'Clear search',
                  onPressed: () {
                    _searchController.clear();
                    setState(() => _searchQuery = '');
                  },
                  icon: const Icon(
                    Icons.close_rounded,
                    color: _kTextSecondary,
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

  Widget _buildNoSearchResultsState() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 38),
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _kCardBorder),
      ),
      child: Column(
        children: [
          const Icon(
            Icons.search_off_rounded,
            color: _kTextSecondary,
            size: 36,
          ),
          const SizedBox(height: 12),
          Text(
            'No downloads matching "${_searchQuery.trim()}"',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: _kTextPrimary,
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: () {
              _searchController.clear();
              setState(() => _searchQuery = '');
            },
            child: const Text(
              'Clear Search',
              style: TextStyle(color: _kAccent, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionTitle(
    String title, {
    required int count,
    required Color color,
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
        Text(
          title,
          style: const TextStyle(
            color: _kTextPrimary,
            fontSize: 14.5,
            fontWeight: FontWeight.w800,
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

  Widget _buildThumbnail(MovieDownloadItem item, {bool completed = false}) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(11),
      child: SizedBox(
        width: 66,
        height: 86,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (item.thumbUrl.isNotEmpty)
              CachedNetworkImage(
                imageUrl: item.thumbUrl,
                fit: BoxFit.cover,
                errorWidget: (_, _, _) => _thumbPlaceholder(),
              )
            else
              _thumbPlaceholder(),
            if (completed)
              Positioned(
                right: 4,
                bottom: 4,
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration: const BoxDecoration(
                    color: _kAccent,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.download_done_rounded,
                    color: Color(0xFF04140F),
                    size: 12,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _thumbPlaceholder() {
    return Container(
      color: _kSurfaceLight,
      child: const Icon(Icons.movie_rounded, color: Colors.white24, size: 28),
    );
  }

  Widget _buildActiveCard(MovieDownloadItem item) {
    final isDownloading = item.isDownloading;
    final isQueued = item.isQueued;
    final isWaitingNet = item.isWaitingNetwork;
    final isFailed = item.isFailed;
    final statusColor = isFailed
        ? _kDanger
        : (isDownloading ? _kAccentCyan : _kGold);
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
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: statusColor.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildThumbnail(item),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: _kTextPrimary,
                    fontSize: 13.8,
                    fontWeight: FontWeight.w700,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 5),
                Row(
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
                    if (isDownloading && item.activeConnections > 1) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: _kAccent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '${item.activeConnections}x Turbo',
                          style: const TextStyle(
                            color: _kAccent,
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                    if (item.quality.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Text(
                        item.quality,
                        style: const TextStyle(
                          color: _kTextSecondary,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: isQueued || (isDownloading && item.totalBytes <= 0)
                        ? null
                        : item.progress,
                    minHeight: 5,
                    backgroundColor: _kSurfaceLight,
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
                    color: isFailed ? _kDanger : _kTextSecondary,
                    fontSize: 11.2,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    if (item.isActive)
                      _actionChip(
                        icon: Icons.pause_rounded,
                        label: 'Pause',
                        color: _kGold,
                        onTap: () {
                          HapticFeedback.lightImpact();
                          _svc.pause(item.id);
                        },
                      )
                    else
                      _actionChip(
                        icon: isFailed
                            ? Icons.refresh_rounded
                            : Icons.play_arrow_rounded,
                        label: isFailed ? 'Retry' : 'Resume',
                        color: _kAccent,
                        onTap: () {
                          HapticFeedback.lightImpact();
                          if (isFailed) {
                            _svc.retry(item.id);
                          } else {
                            _svc.resume(item.id);
                          }
                        },
                      ),
                    const SizedBox(width: 8),
                    _actionChip(
                      icon: Icons.close_rounded,
                      label: 'Cancel',
                      color: _kDanger,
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

  Widget _buildCompletedCard(MovieDownloadItem item) {
    final sizeBytes = item.totalBytes > 0
        ? item.totalBytes
        : item.receivedBytes;
    final hasFile = item.hasLocalFile;

    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () {
        HapticFeedback.lightImpact();
        _svc.openOfflinePlayer(context, item);
      },
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: _kCardBg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: hasFile
                ? _kAccent.withValues(alpha: 0.28)
                : _kDanger.withValues(alpha: 0.35),
          ),
        ),
        child: Row(
          children: [
            _buildThumbnail(item, completed: hasFile),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: _kTextPrimary,
                      fontSize: 13.8,
                      fontWeight: FontWeight.w700,
                      height: 1.2,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      if (item.quality.isNotEmpty)
                        _metaTag(item.quality, color: _kAccent),
                      if (item.language.isNotEmpty)
                        _metaTag(item.language, color: _kAccentCyan),
                      if (sizeBytes > 0)
                        _metaTag(MovieDownloadService.formatBytes(sizeBytes)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    hasFile
                        ? 'Downloads/MRDb/${item.fileName}'
                        : 'File missing from Downloads/MRDb',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: hasFile ? _kTextSecondary : _kDanger,
                      fontSize: 11,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      _actionChip(
                        icon: Icons.play_arrow_rounded,
                        label: 'Play',
                        color: _kAccent,
                        filled: true,
                        onTap: () {
                          HapticFeedback.lightImpact();
                          _svc.openOfflinePlayer(context, item);
                        },
                      ),
                      const SizedBox(width: 8),
                      _actionChip(
                        icon: Icons.share_rounded,
                        label: 'Share',
                        color: _kTextPrimary,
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
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          color: _kDanger,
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

  Widget _metaTag(String text, {Color color = _kTextSecondary}) {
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
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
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
              color: filled ? const Color(0xFF04140F) : color,
            ),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                color: filled ? const Color(0xFF04140F) : color,
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 46),
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _kCardBorder),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: _kAccent.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.download_for_offline_rounded,
              color: _kAccent,
              size: 40,
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            'No Downloaded Movies Yet',
            style: TextStyle(
              color: _kTextPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Tap Download on any movie in Stream or Movie Preview to save it to Downloads/MRDb for offline watching — even in the background.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: _kTextSecondary,
              fontSize: 12.5,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}
