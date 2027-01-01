import 'package:amicons/amicons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:loading_animation_widget/loading_animation_widget.dart';
import 'package:mrdb/home/bottom_nav.dart';
import 'package:mrdb/home/navs/downloads_page.dart';
import 'package:mrdb/home/navs/owner/admin_page.dart';
import 'package:mrdb/home/navs/owner/telegram_videos_page.dart';
import 'package:mrdb/services/app_theme_service.dart';
import 'package:mrdb/services/app_update_service.dart';
import 'package:mrdb/services/movie_download_service.dart';
import 'package:mrdb/services/network_service.dart';
import 'package:mrdb/services/telegram_auth_service.dart';
import 'package:mrdb/widgets/app_update_capsule.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../main.dart';

class About extends ConsumerStatefulWidget {
  const About({super.key});

  @override
  ConsumerState<About> createState() => _AboutState();
}

class _AboutState extends ConsumerState<About> {
  bool _isLoading = true;
  bool _isOwner = false;
  bool _isCheckingUpdate = false;
  String _appVersion = '3.0.0';
  TelegramUserSession? _tgSession;

  @override
  void initState() {
    super.initState();
    final existing = TelegramAuthService.instance.currentSession;
    if (existing != null) {
      _tgSession = existing;
      _isOwner = existing.isOwner;
      _isLoading = false;
    }
    _loadAccountDetails();
  }

  Future<void> _loadAccountDetails() async {
    try {
      final pkg = await AppUpdateService.instance.getPackageInfo();
      if (mounted && pkg.version.trim().isNotEmpty) {
        setState(() => _appVersion = pkg.version.trim());
      }
      final session =
          TelegramAuthService.instance.currentSession ??
          await TelegramAuthService.instance.loadSession();

      if (mounted) {
        setState(() {
          if (pkg.version.trim().isNotEmpty) {
            _appVersion = pkg.version.trim();
          }
          _isOwner = session?.isOwner ?? false;
          _tgSession = session;
          _isLoading = false;
        });
      }

      if (session != null) {
        final isOwner = await TelegramAuthService.instance
            .syncUserProfileAndOwner(session);
        if (mounted && _isOwner != isOwner) {
          setState(() => _isOwner = isOwner);
        }
      }
    } catch (e) {
      debugPrint('Telegram account load error: $e');
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _confirmDisconnect() async {
    HapticFeedback.lightImpact();
    final palette = AppPalette.of(context);
    final shouldDisconnect = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: palette.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: palette.border),
        ),
        title: Text(
          'Disconnect Telegram?',
          style: TextStyle(
            color: palette.textPrimary,
            fontSize: 17,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: Text(
          'You will return to the Connect to Telegram screen until you link your account again.',
          style: TextStyle(
            color: palette.textSecondary,
            fontSize: 13.5,
            height: 1.4,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel',
              style: TextStyle(color: palette.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              'Disconnect',
              style: TextStyle(
                color: palette.danger,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
    if (shouldDisconnect == true) {
      await TelegramAuthService.instance.disconnect();
    }
  }

  Future<void> _launchExternalUrl(String url) async {
    HapticFeedback.lightImpact();
    try {
      Uri uri;
      if (url.contains('@') && !url.startsWith('http')) {
        uri = Uri(
          scheme: 'mailto',
          path: url,
          queryParameters: {
            'subject': 'MRDb App Feedback',
            'body': 'Hi Nihal,\n\nI am reaching out regarding MRDb...',
          },
        );
      } else {
        if (!await NetworkService.instance.hasInternet()) {
          if (mounted) {
            showScaffoldMsg(context, txt: 'No internet connection');
          }
          return;
        }
        uri = Uri.parse(url);
      }
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      } else if (mounted) {
        showScaffoldMsg(context, txt: 'Could not open link');
      }
    } catch (_) {
      if (mounted) {
        showScaffoldMsg(context, txt: 'Error opening link');
      }
    }
  }

  Future<void> _handleCheckForUpdates() async {
    if (_isCheckingUpdate) return;
    HapticFeedback.lightImpact();

    final current = AppUpdateService.instance.state;
    if (current.hasAvailableUpdate && current.info != null) {
      AppUpdateCapsuleController.instance.expand();
      return;
    }

    setState(() => _isCheckingUpdate = true);
    try {
      final hasNet = await NetworkService.instance.hasInternet(
        forceRefresh: true,
      );
      if (!hasNet) {
        if (mounted) {
          showScaffoldMsg(context, txt: 'No internet connection');
        }
        return;
      }

      final update = await AppUpdateService.instance.checkForUpdate(
        forceCheck: true,
      );
      if (!mounted) return;
      if (update != null) {
        AppUpdateCapsuleController.instance.expand();
      } else {
        showScaffoldMsg(context, txt: 'MRDb is up to date (v$_appVersion)');
      }
    } finally {
      if (mounted) setState(() => _isCheckingUpdate = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        ref.read(currentIndexProvider.notifier).state = 0;
      },
      child: Scaffold(
        backgroundColor: palette.bg,
        appBar: AppBar(
          backgroundColor: palette.bg,
          elevation: 0,
          surfaceTintColor: Colors.transparent,
          toolbarHeight: 60,
          titleSpacing: 18,
          title: Text(
            'Account',
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 23,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.4,
            ),
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Center(child: _buildAppBarThemeSwitch(palette)),
            ),
          ],
        ),
        body: _isLoading
            ? Center(
                child: LoadingAnimationWidget.threeArchedCircle(
                  color: palette.accent,
                  size: 36,
                ),
              )
            : Column(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _buildAccountHeroCard(palette),
                          const SizedBox(height: 22),
                          const _SectionLabel('Your Space'),
                          const SizedBox(height: 10),
                          _buildMediaGroup(palette),
                          const SizedBox(height: 16),
                          _buildAppInfoGroup(palette),
                          const SizedBox(height: 24),
                          const _SectionLabel('Connect & Support'),
                          const SizedBox(height: 10),
                          _buildContactRow(palette),
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 98),
                    child: Center(child: _buildFooterSignature(palette)),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildAppBarThemeSwitch(AppPalette palette) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: AppThemeService.instance.themeModeNotifier,
      builder: (context, mode, _) {
        final isLight = mode == ThemeMode.light;
        return Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: palette.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Builder(
                builder: (chipCtx) => _ThemeChoiceChip(
                  label: 'Dark',
                  icon: Icons.dark_mode_rounded,
                  selected: !isLight,
                  palette: palette,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    AppThemeService.instance.switchWithReveal(
                      ThemeMode.dark,
                      origin: AppThemeService.originForContext(chipCtx),
                    );
                  },
                ),
              ),
              const SizedBox(width: 2),
              Builder(
                builder: (chipCtx) => _ThemeChoiceChip(
                  label: 'White',
                  icon: Icons.light_mode_rounded,
                  selected: isLight,
                  palette: palette,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    AppThemeService.instance.switchWithReveal(
                      ThemeMode.light,
                      origin: AppThemeService.originForContext(chipCtx),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildAccountHeroCard(AppPalette palette) {
    final session = _tgSession;
    final displayName = session?.displayName ?? 'Not connected';
    final initialsSource = (session?.firstName?.isNotEmpty == true)
        ? session!.firstName!
        : displayName.replaceFirst('@', '');
    final initial =
        initialsSource.isNotEmpty ? initialsSource[0].toUpperCase() : 'T';

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      palette.accent.withValues(alpha: 0.24),
                      palette.telegramBlue.withValues(alpha: 0.22),
                    ],
                  ),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: palette.accent.withValues(alpha: 0.55),
                    width: 1.5,
                  ),
                ),
                child: Center(
                  child: session != null
                      ? Text(
                          initial,
                          style: TextStyle(
                            color: palette.textPrimary,
                            fontSize: 21,
                            fontWeight: FontWeight.w800,
                          ),
                        )
                      : Icon(
                          Icons.send_rounded,
                          color: palette.telegramBlue,
                          size: 22,
                        ),
                ),
              ),
              if (session != null)
                Positioned(
                  right: -1,
                  bottom: -1,
                  child: Container(
                    width: 15,
                    height: 15,
                    decoration: BoxDecoration(
                      color: const Color(0xFF22C55E),
                      shape: BoxShape.circle,
                      border: Border.all(color: palette.surface, width: 2.2),
                    ),
                  ),
                ),
            ],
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
                        displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: palette.textPrimary,
                          fontSize: 16.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.2,
                        ),
                      ),
                    ),
                    if (_isOwner) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: palette.accent,
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          'Owner',
                          style: TextStyle(
                            color: palette.accentForeground,
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  session != null
                      ? 'Synced with @${TelegramAuthService.defaultBotUsername}'
                      : 'Connect Telegram to sync sent movies',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          if (session != null) ...[
            const SizedBox(width: 8),
            Material(
              color: palette.danger.withValues(alpha: 0.11),
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _confirmDisconnect,
                child: Padding(
                  padding: const EdgeInsets.all(9),
                  child: Icon(
                    Icons.logout_rounded,
                    color: palette.danger,
                    size: 18,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMediaGroup(AppPalette palette) {
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: _BentoActionCard(
                icon: Icons.cloud_queue_rounded,
                iconColor: palette.telegramBlue,
                title: 'My Telegram Files',
                subtitle: 'Bot files & codes',
                palette: palette,
                onTap: () {
                  HapticFeedback.lightImpact();
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const TelegramVideosPage(),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ListenableBuilder(
                listenable: MovieDownloadService.instance,
                builder: (context, _) {
                  final svc = MovieDownloadService.instance;
                  final activeCount = svc.activeCount;
                  final completedCount = svc.completedItems.length;
                  final subtitle = activeCount > 0
                      ? '$activeCount downloading'
                      : (completedCount > 0
                            ? '$completedCount saved offline'
                            : 'Watch offline');
                  return _BentoActionCard(
                    icon: Icons.download_for_offline_rounded,
                    iconColor: palette.accentInk,
                    title: 'Downloads',
                    subtitle: subtitle,
                    badgeText: activeCount > 0 ? '$activeCount' : null,
                    palette: palette,
                    onTap: () {
                      HapticFeedback.lightImpact();
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const DownloadsPage(),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
        if (_isOwner) ...[
          const SizedBox(height: 12),
          Container(
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: palette.border),
            ),
            child: _MenuTile(
              icon: Icons.admin_panel_settings_rounded,
              iconColor: palette.warning,
              title: 'Admin Panel',
              subtitle: 'Manage users, streams & bot settings',
              onTap: () {
                HapticFeedback.lightImpact();
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const AdminPage()),
                );
              },
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildAppInfoGroup(AppPalette palette) {
    return Container(
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        children: [
          ListenableBuilder(
            listenable: AppUpdateService.instance,
            builder: (context, _) {
              final state = AppUpdateService.instance.state;
              final info = state.info;
              final hasUpdate = state.hasAvailableUpdate && info != null;
              final isDownloading = state.isDownloadingOrVerifying;
              final isReady =
                  state.phase == AppUpdatePhase.readyToInstall ||
                  state.phase == AppUpdatePhase.installing;
              final needsPermission =
                  state.phase == AppUpdatePhase.needsPermission;
              final Color accentColor =
                  needsPermission ? palette.warning : palette.accent;

              String title = 'App Updates';
              String subtitle = 'Current version v$_appVersion';
              if (isDownloading) {
                final pct = state.progress != null
                    ? '${(state.progress! * 100).round()}% • '
                    : '';
                title = 'Downloading Update...';
                subtitle = '$pct${state.formattedProgress}';
              } else if (isReady && info != null) {
                title = 'Update Ready to Install';
                subtitle = 'Tap to install v${info.latestVersion}';
              } else if (needsPermission && info != null) {
                title = 'Finish App Update';
                subtitle = 'Permission needed for v${info.latestVersion}';
              } else if (hasUpdate) {
                title = 'Update Available';
                subtitle = 'v$_appVersion → v${info.latestVersion}';
              }

              Widget? customTrailing;
              if (_isCheckingUpdate) {
                customTrailing = LoadingAnimationWidget.threeArchedCircle(
                  color: palette.accent,
                  size: 18,
                );
              } else if (isDownloading) {
                customTrailing = SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    value: state.progress,
                    strokeWidth: 2.2,
                    color: accentColor,
                    backgroundColor: palette.border,
                  ),
                );
              } else if (hasUpdate) {
                customTrailing = Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: accentColor,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    isReady ? 'Install' : 'Update',
                    style: TextStyle(
                      color: palette.accentForeground,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                );
              }

              return _MenuTile(
                icon: isReady
                    ? Icons.install_mobile_rounded
                    : (hasUpdate
                          ? Icons.auto_awesome_rounded
                          : Icons.system_update_rounded),
                iconColor: accentColor,
                title: title,
                subtitle: subtitle,
                subtitleColor: hasUpdate ? accentColor : palette.textSecondary,
                trailingWidget: customTrailing,
                onTap: _isCheckingUpdate ? null : _handleCheckForUpdates,
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildContactRow(AppPalette palette) {
    return Row(
      children: [
        Expanded(
          child: _ContactPill(
            icon: Amicons.lucide_mail,
            label: 'Email',
            color: palette.telegramBlue,
            onTap: () => _launchExternalUrl('nihalthoppil16@gmail.com'),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _ContactPill(
            icon: Amicons.lucide_instagram,
            label: 'Instagram',
            color: const Color(0xFFEC4899),
            onTap: () =>
                _launchExternalUrl('https://www.instagram.com/nihh____al'),
          ),
        ),
      ],
    );
  }

  Widget _buildFooterSignature(AppPalette palette) {
    return Text(
      'MRDb v$_appVersion • Made by Nihal M',
      style: TextStyle(
        color: palette.textMuted,
        fontSize: 11.5,
        fontWeight: FontWeight.w500,
      ),
    );
  }
}

class _ThemeChoiceChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final AppPalette palette;
  final VoidCallback onTap;

  const _ThemeChoiceChip({
    required this.label,
    required this.icon,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? palette.accent : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 13.5,
              color: selected ? palette.accentForeground : palette.textMuted,
            ),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                color: selected ? palette.accentForeground : palette.textMuted,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        text,
        style: TextStyle(
          color: palette.textSecondary,
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

class _MenuTile extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final Color? subtitleColor;
  final Widget? trailingWidget;
  final VoidCallback? onTap;

  const _MenuTile({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    this.subtitleColor,
    this.trailingWidget,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: iconColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: iconColor, size: 20),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: subtitleColor ?? palette.textSecondary,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
            ),
            if (trailingWidget != null)
              trailingWidget!
            else
              Icon(
                Icons.chevron_right_rounded,
                color: palette.textMuted,
                size: 20,
              ),
          ],
        ),
      ),
    );
  }
}

class _BentoActionCard extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final String? badgeText;
  final AppPalette palette;
  final VoidCallback onTap;

  const _BentoActionCard({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    this.badgeText,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: palette.surface,
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: palette.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: iconColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: Icon(icon, color: iconColor, size: 20),
                  ),
                  const Spacer(),
                  if (badgeText != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: palette.accent,
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        badgeText!,
                        style: TextStyle(
                          color: palette.accentForeground,
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    )
                  else
                    Icon(
                      Icons.arrow_forward_ios_rounded,
                      size: 13,
                      color: palette.textMuted,
                    ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.1,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                subtitle,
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
      ),
    );
  }
}

class _ContactPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _ContactPill({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 11),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: palette.border),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: color, size: 16),
              const SizedBox(width: 6),
              Text(
                label,
                maxLines: 1,
                style: TextStyle(
                  color: palette.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
