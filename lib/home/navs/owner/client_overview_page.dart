import 'package:cached_network_image/cached_network_image.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:loading_animation_widget/loading_animation_widget.dart';
import 'package:mrdb/constens/keys.dart';
import 'package:mrdb/home/navs/first_page/preview_page.dart';
import 'package:mrdb/services/app_theme_service.dart';
import 'package:mrdb/services/network_service.dart';
import 'package:mrdb/widgets/network_status_widgets.dart';
import 'package:shimmer/shimmer.dart';
import '../../../main.dart';

class ClientOverviewPage extends StatefulWidget {
  final String clientId;
  final Map<String, dynamic> clientData;

  const ClientOverviewPage({
    super.key,
    required this.clientId,
    required this.clientData,
  });

  @override
  State<ClientOverviewPage> createState() => _ClientOverviewPageState();
}

class _ClientOverviewPageState extends State<ClientOverviewPage> {
  AppPalette get _p => AppPalette.of(context);
  Color get _kBgColor => _p.bg;
  Color get _kCardBg => _p.surface;
  Color get _kCardBorder => _p.border;
  Color get _kAccent => _p.accent;
  Color get _kTextPrimary => _p.textPrimary;
  Color get _kTextSecondary => _p.textSecondary;
  Color get _kTextMuted => _p.textMuted;

  late bool _isOwner;
  bool _isUpdatingOwner = false;

  @override
  void initState() {
    super.initState();
    _isOwner = widget.clientData['owner'] == true;
  }

  Future<void> _toggleOwnerStatus(bool value) async {
    if (!await NetworkService.instance.hasInternet(forceRefresh: true)) {
      if (mounted) {
        showScaffoldMsg(context, txt: 'No internet connection');
      }
      return;
    }
    setState(() => _isUpdatingOwner = true);
    HapticFeedback.mediumImpact();
    try {
      await FirebaseFirestore.instance
          .collection(AppConstants.tgUsersCollection)
          .doc(widget.clientId)
          .set({'owner': value}, SetOptions(merge: true))
          .timeout(const Duration(seconds: 6));

      if (mounted) {
        setState(() {
          _isOwner = value;
          _isUpdatingOwner = false;
        });
        showScaffoldMsg(
          context,
          txt: value ? 'Owner access granted' : 'Owner access revoked',
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isUpdatingOwner = false);
        showScaffoldMsg(context, txt: 'Error updating status: $e');
      }
    }
  }

  String _formatTimestamp(dynamic timestamp) {
    if (timestamp is Timestamp) {
      final date = timestamp.toDate();
      return '${date.day}/${date.month}/${date.year} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
    }
    return 'Unknown';
  }

  @override
  Widget build(BuildContext context) {
    final uname = (widget.clientData['username'] ?? '').toString().trim();
    final firstName = (widget.clientData['firstName'] ?? '').toString().trim();
    final displayName = (widget.clientData['displayName'] ?? '').toString().trim();
    final label = displayName.isNotEmpty
        ? displayName
        : (uname.isNotEmpty
              ? '@$uname'
              : (firstName.isNotEmpty ? firstName : 'Telegram #${widget.clientId}'));
    final createdAt = _formatTimestamp(widget.clientData['createdAt']);
    final lastSeenAt = _formatTimestamp(widget.clientData['lastSeenAt']);

    return Scaffold(
      backgroundColor: _kBgColor,
      appBar: AppBar(
        backgroundColor: _kBgColor,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: _kTextPrimary,
                fontSize: 17,
                fontWeight: FontWeight.bold,
              ),
            ),
            Text(
              'Telegram User & Liked Movies',
              style: TextStyle(
                color: _kTextSecondary,
                fontSize: 11.5,
              ),
            ),
          ],
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Telegram User Overview Card ──────────────────────────────────
            _buildUserProfileCard(label, uname, firstName, createdAt, lastSeenAt),
            const SizedBox(height: 20),

            // ── Liked Movies Header ──────────────────────────────────────────
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    const Icon(Icons.favorite_rounded, color: Color(0xFFFF4D6D), size: 18),
                    const SizedBox(width: 8),
                    Text(
                      'Liked Movies',
                      style: TextStyle(
                        color: _kTextPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),

            // ── Liked Movies Stream ──────────────────────────────────────────
            _buildLikedMoviesSection(),
            const SizedBox(height: 40),
          ],
        ),
      ),
    );
  }

  Widget _buildUserProfileCard(
    String label,
    String uname,
    String firstName,
    String createdAt,
    String lastSeenAt,
  ) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _kCardBorder),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: _p.telegramBlue.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.send_rounded, color: _p.telegramBlue, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: _kTextPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        if (_isOwner) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: _p.warning.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: _p.warning.withValues(alpha: 0.3)),
                            ),
                            child: Text(
                              'Owner',
                              style: TextStyle(
                                color: _p.warning,
                                fontSize: 9.5,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      uname.isNotEmpty
                          ? '@${uname.replaceFirst('@', '')}'
                          : (firstName.isNotEmpty ? firstName : 'Telegram Account'),
                      style: TextStyle(
                        color: _kTextSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Divider(height: 1, color: _p.divider),
          const SizedBox(height: 12),
          _buildInfoRow(
            'Telegram ID',
            widget.clientId,
            isId: true,
            trailing: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () {
                HapticFeedback.lightImpact();
                Clipboard.setData(ClipboardData(text: widget.clientId));
                showScaffoldMsg(context, txt: 'Telegram ID copied');
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Icon(Icons.copy_rounded, color: _kAccent, size: 14),
              ),
            ),
          ),
          const SizedBox(height: 8),
          _buildInfoRow('First Seen', createdAt),
          if (lastSeenAt != 'Unknown') ...[
            const SizedBox(height: 8),
            _buildInfoRow('Last Seen', lastSeenAt),
          ],
          const SizedBox(height: 14),
          Divider(height: 1, color: _p.divider),
          const SizedBox(height: 10),

          // ── Owner toggle ─────────────────────────────────────────────────
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Owner Privileges',
                    style: TextStyle(
                      color: _kTextPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    'Allows managing users, streams & bot controls',
                    style: TextStyle(
                      color: _kTextSecondary,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
              _isUpdatingOwner
                  ? SizedBox(
                      width: 32,
                      height: 32,
                      child: Center(
                        child: LoadingAnimationWidget.inkDrop(color: _kAccent, size: 14),
                      ),
                    )
                  : Switch.adaptive(
                      value: _isOwner,
                      activeTrackColor: _kAccent,
                      onChanged: _toggleOwnerStatus,
                    ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildInfoRow(String label, String value, {bool isId = false, Widget? trailing}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(
            color: _kTextMuted,
            fontSize: 12,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Flexible(
                child: Text(
                  value,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    color: _kTextPrimary,
                    fontSize: 12,
                    fontWeight: isId ? FontWeight.normal : FontWeight.w600,
                    fontFamily: isId ? 'monospace' : null,
                  ),
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 4),
                trailing,
              ],
            ],
          ),
        ),
      ],
    );
  }

  // ── Liked Movies List ──────────────────────────────────────────────────────
  Widget _buildLikedMoviesSection() {
    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance
          .collection(AppConstants.tgUsersCollection)
          .doc(widget.clientId)
          .collection('liked')
          .where('delete', isEqualTo: false)
          .snapshots(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: LoadingAnimationWidget.threeArchedCircle(color: _kAccent, size: 30),
            ),
          );
        }

        if (snapshot.hasError) {
          return NetworkStateView(
            compact: true,
            failureType: NetworkFailureType.serverOrBlocked,
            customMessage: 'Failed to load favorites. Check your connection and try again.',
            onRetry: () => setState(() {}),
          );
        }

        final docs = snapshot.data?.docs ?? [];
        if (docs.isEmpty) {
          return Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 20),
            decoration: BoxDecoration(
              color: _kCardBg,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: _kCardBorder),
            ),
            child: Column(
              children: [
                Icon(Icons.movie_outlined, color: _kTextMuted, size: 40),
                const SizedBox(height: 10),
                Text(
                  'No Liked Movies Yet',
                  style: TextStyle(
                    color: _kTextPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'This Telegram user has not added any favorites.',
                  style: TextStyle(
                    color: _kTextSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          );
        }

        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: docs.length,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            childAspectRatio: 0.58,
            crossAxisSpacing: 10,
            mainAxisSpacing: 12,
          ),
          itemBuilder: (context, index) {
            final movie = Map<String, dynamic>.from(docs[index].data() as Map);
            final title = (movie['title'] ?? 'Movie').toString();
            final poster = (movie['img'] ?? movie['poster_path'] ?? '').toString();
            final rating = (movie['rating'] ?? 0.0).toString();
            final year = (movie['year'] ?? '').toString();
            final movieId = movie['id'] ?? movie['movId'] ?? docs[index].id;

            return InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () {
                HapticFeedback.lightImpact();
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => MoviePreview(
                      movieId: movieId,
                      initialMovie: movie,
                      posterPath: poster,
                      title: title,
                      backdropPath: movie['backdrop_path']?.toString(),
                      subtitle: year,
                      heroTag: 'client_fav_${widget.clientId}_$movieId',
                    ),
                  ),
                );
              },
              child: Container(
                decoration: BoxDecoration(
                  color: _kCardBg,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: _kCardBorder),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Poster
                      Expanded(
                        child: Hero(
                          tag: 'client_fav_${widget.clientId}_$movieId',
                          child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (poster.isNotEmpty)
                              CachedNetworkImage(
                                imageUrl: poster.startsWith('http')
                                    ? poster
                                    : '${AppConstants.baseImageUrl}$poster',
                                fit: BoxFit.cover,
                                placeholder: (context, url) => Shimmer.fromColors(
                                  baseColor: _p.shimmerBase,
                                  highlightColor: _p.shimmerHighlight,
                                  child: Container(color: _p.surfaceElevated),
                                ),
                                errorWidget: (context, url, error) => Center(
                                  child: Icon(Icons.broken_image_rounded, color: _kTextMuted, size: 24),
                                ),
                              )
                            else
                              Container(
                                color: _p.surfaceElevated,
                                child: Center(
                                  child: Icon(Icons.movie_rounded, color: _kTextMuted, size: 24),
                                ),
                              ),
                            if (rating != '0' && rating != '0.0')
                              Positioned(
                                top: 6,
                                right: 6,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.75),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(Icons.star_rounded, color: Colors.amber, size: 11),
                                      const SizedBox(width: 2),
                                      Text(
                                        rating.length > 3 ? rating.substring(0, 3) : rating,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 10,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                        ),
                      ),
                      // Title
                      Padding(
                        padding: const EdgeInsets.all(6),
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: _kTextPrimary,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
