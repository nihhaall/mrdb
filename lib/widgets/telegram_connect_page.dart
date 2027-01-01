import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mrdb/home/bottom_nav.dart';
import 'package:mrdb/provider/client.dart';
import 'package:mrdb/services/app_theme_service.dart';
import 'package:mrdb/services/telegram_auth_service.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

/// Routes directly to [MainScreen] when authenticated with Telegram, or shows
/// [TelegramConnectPage] on first open.
class TelegramAuthGate extends StatefulWidget {
  const TelegramAuthGate({super.key});

  @override
  State<TelegramAuthGate> createState() => _TelegramAuthGateState();
}

class _TelegramAuthGateState extends State<TelegramAuthGate> {
  @override
  void initState() {
    super.initState();
    _syncClientProvider(TelegramAuthService.instance.currentSession);
  }

  void _syncClientProvider(TelegramUserSession? session) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<ClientProvider>().setClientId(session?.userDocId);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TelegramUserSession?>(
      valueListenable: TelegramAuthService.instance.sessionNotifier,
      builder: (context, session, _) {
        if (session != null && session.telegramUserId > 0) {
          _syncClientProvider(session);
          return const MainScreen();
        }
        _syncClientProvider(null);
        return TelegramConnectPage(
          onConnected: (linked) {
            if (!mounted) return;
            context.read<ClientProvider>().setClientId(linked.userDocId);
          },
        );
      },
    );
  }
}

/// First-time onboarding screen asking the user to connect their Telegram
/// account to `@FileToSpeedLink_Bot`.
class TelegramConnectPage extends StatefulWidget {
  final ValueChanged<TelegramUserSession>? onConnected;

  const TelegramConnectPage({super.key, this.onConnected});

  @override
  State<TelegramConnectPage> createState() => _TelegramConnectPageState();
}

class _ConnectPalette {
  final Color bg;
  final Color card;
  final Color border;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color primaryButtonBg;
  final Color primaryButtonFg;
  final Color secondaryButtonBg;
  final Color accent;
  final Color accentInk;
  final Color accentFg;
  final Color success;
  final Color error;
  final Color stepIdleBg;
  final Color stepIdleBorder;

  const _ConnectPalette({
    required this.bg,
    required this.card,
    required this.border,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.primaryButtonBg,
    required this.primaryButtonFg,
    required this.secondaryButtonBg,
    required this.accent,
    required this.accentInk,
    required this.accentFg,
    required this.success,
    required this.error,
    required this.stepIdleBg,
    required this.stepIdleBorder,
  });

  factory _ConnectPalette.of(BuildContext context) {
    final p = AppPalette.of(context);
    return _ConnectPalette(
      bg: p.bg,
      card: p.surface,
      border: p.border,
      textPrimary: p.textPrimary,
      textSecondary: p.textSecondary,
      textMuted: p.textMuted,
      primaryButtonBg: p.secondary,
      primaryButtonFg: p.secondaryForeground,
      secondaryButtonBg: p.surface,
      accent: p.accent,
      accentInk: p.accentInk,
      accentFg: p.accentForeground,
      success: const Color(0xFF16A34A),
      error: p.danger,
      stepIdleBg: p.surfaceElevated,
      stepIdleBorder: p.border,
    );
  }
}

class _TelegramConnectPageState extends State<TelegramConnectPage>
    with WidgetsBindingObserver {
  static const MethodChannel _deepLinksChannel = MethodChannel(
    'com.mrdb.flit/deep_links',
  );

  String? _pendingToken;
  bool _waitingForTelegram = false;
  bool _checking = false;
  String? _statusMessage;
  bool _isError = false;
  bool _linkCopied = false;
  Timer? _pollTimer;
  Timer? _resumeRetryTimer;
  Timer? _copiedResetTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _deepLinksChannel.setMethodCallHandler(_handleDeepLinkCall);
    _initPendingToken();
    unawaited(_consumeInitialDeepLink());
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _resumeRetryTimer?.cancel();
    _copiedResetTimer?.cancel();
    _deepLinksChannel.setMethodCallHandler(null);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<dynamic> _handleDeepLinkCall(MethodCall call) async {
    if (call.method == 'onDeepLink') {
      final rawUri = call.arguments?.toString();
      if (rawUri != null && rawUri.isNotEmpty) {
        unawaited(_handleIncomingDeepLink(rawUri));
      }
    }
    return null;
  }

  Future<void> _consumeInitialDeepLink() async {
    try {
      final rawUri = await _deepLinksChannel.invokeMethod<String>(
        'getInitialDeepLink',
      );
      if (rawUri != null && rawUri.isNotEmpty && mounted) {
        await _handleIncomingDeepLink(rawUri);
      }
    } catch (_) {}
  }

  Future<void> _handleIncomingDeepLink(String rawUri) async {
    final uri = Uri.tryParse(rawUri);
    if (uri == null || uri.scheme.toLowerCase() != 'mrdb') return;
    final tokenFromUri = uri.queryParameters['token']?.trim() ?? '';
    final token = tokenFromUri.isNotEmpty
        ? tokenFromUri
        : (_pendingToken ??
              await TelegramAuthService.instance.getOrCreatePendingToken());
    if (!mounted || token.isEmpty) return;
    setState(() {
      _pendingToken = token;
      _waitingForTelegram = true;
      _isError = false;
      _statusMessage = 'Finishing connection...';
    });
    _startPolling();
    await _verifyLink(userTriggered: false);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _waitingForTelegram) {
      unawaited(_verifyLink(userTriggered: false));
      _resumeRetryTimer?.cancel();
      _resumeRetryTimer = Timer(const Duration(milliseconds: 700), () {
        if (mounted && _waitingForTelegram) {
          unawaited(_verifyLink(userTriggered: false));
        }
      });
    }
  }

  Future<void> _initPendingToken() async {
    final token = await TelegramAuthService.instance.getOrCreatePendingToken();
    if (!mounted) return;
    setState(() => _pendingToken = token);
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!mounted || !_waitingForTelegram) return;
      unawaited(_verifyLink(userTriggered: false));
    });
  }

  Future<void> _openTelegramBot() async {
    HapticFeedback.mediumImpact();
    final token =
        _pendingToken ??
        await TelegramAuthService.instance.getOrCreatePendingToken();
    if (!mounted) return;
    setState(() {
      _pendingToken = token;
      _waitingForTelegram = true;
      _isError = false;
      _statusMessage = 'Waiting for Start in Telegram...';
    });
    _startPolling();

    final uri = TelegramAuthService.buildTelegramConnectUri(token);
    try {
      final launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched && mounted) {
        setState(() {
          _isError = true;
          _statusMessage =
              'Could not open Telegram. Install Telegram or copy the link below.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _isError = true;
          _statusMessage = 'Could not open Telegram app.';
        });
      }
    }
  }

  Future<void> _verifyLink({required bool userTriggered}) async {
    if (_checking) return;
    final token = _pendingToken;
    if (token == null || token.isEmpty) return;

    if (userTriggered && mounted) {
      setState(() {
        _checking = true;
        _isError = false;
        _statusMessage = 'Checking connection...';
      });
    } else {
      _checking = true;
    }

    final result = await TelegramAuthService.instance.checkLinkStatus(token);
    if (!mounted) return;

    setState(() => _checking = false);

    if (result.connected && result.session != null) {
      _pollTimer?.cancel();
      widget.onConnected?.call(result.session!);
      return;
    }

    if (userTriggered) {
      setState(() {
        _isError = true;
        _statusMessage =
            result.errorMessage ??
            'Not linked yet. Tap Start in Telegram, then come back.';
      });
    } else if (result.endpointUnsupported) {
      _pollTimer?.cancel();
      setState(() {
        _isError = true;
        _statusMessage = result.errorMessage;
      });
    }
  }

  Future<void> _copyConnectLink() async {
    HapticFeedback.selectionClick();
    final token =
        _pendingToken ??
        await TelegramAuthService.instance.getOrCreatePendingToken();
    final uri = TelegramAuthService.buildTelegramConnectUri(token);
    await Clipboard.setData(ClipboardData(text: uri.toString()));
    if (!mounted) return;
    _copiedResetTimer?.cancel();
    setState(() {
      _waitingForTelegram = true;
      _isError = false;
      _linkCopied = true;
      _statusMessage = 'Link copied. Open it in Telegram and tap Start.';
    });
    _copiedResetTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) {
        setState(() => _linkCopied = false);
      }
    });
    _startPolling();
  }

  @override
  Widget build(BuildContext context) {
    final palette = _ConnectPalette.of(context);
    final isLight = Theme.of(context).brightness == Brightness.light;
    return Scaffold(
      backgroundColor: palette.bg,
      body: SafeArea(
        child: Stack(
          children: [
            Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 56, 24, 24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 400),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildHeroIcon(palette),
                      const SizedBox(height: 22),
                      Text(
                        'Connect Telegram',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: palette.textPrimary,
                          fontSize: 26,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.5,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Send any movie file to our bot to stream it in MRDb.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: palette.textSecondary,
                          fontSize: 14,
                          height: 1.45,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: palette.accent,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.smart_toy_outlined,
                              size: 14,
                              color: palette.accentFg,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                '@${TelegramAuthService.defaultBotUsername}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: palette.accentFg,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 26),
                      _buildStepsCard(palette),
                      AnimatedSize(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        child: _statusMessage == null
                            ? const SizedBox.shrink()
                            : Padding(
                                padding: const EdgeInsets.only(top: 16),
                                child: _buildStatusBanner(palette),
                              ),
                      ),
                      const SizedBox(height: 24),
                      SizedBox(
                        width: double.infinity,
                        height: 54,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: palette.primaryButtonBg,
                            foregroundColor: palette.primaryButtonFg,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                            ),
                          ),
                          onPressed: _openTelegramBot,
                          icon: const Icon(Icons.send_rounded, size: 19),
                          label: Text(
                            _waitingForTelegram
                                ? 'Open Telegram Again'
                                : 'Open Telegram',
                            style: const TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                      AnimatedSize(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        child: !_waitingForTelegram
                            ? const SizedBox.shrink()
                            : Padding(
                                padding: const EdgeInsets.only(top: 10),
                                child: SizedBox(
                                  width: double.infinity,
                                  height: 48,
                                  child: OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: palette.textPrimary,
                                      backgroundColor:
                                          palette.secondaryButtonBg,
                                      side: BorderSide(color: palette.border),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                    ),
                                    onPressed: _checking
                                        ? null
                                        : () => _verifyLink(userTriggered: true),
                                    icon: _checking
                                        ? SizedBox(
                                            width: 16,
                                            height: 16,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: palette.accent,
                                            ),
                                          )
                                        : Icon(
                                            Icons.refresh_rounded,
                                            color: palette.accent,
                                            size: 18,
                                          ),
                                    label: Text(
                                      _checking
                                          ? 'Checking...'
                                          : 'Check Connection',
                                      style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                      ),
                      const SizedBox(height: 12),
                      TextButton.icon(
                        onPressed: _copyConnectLink,
                        icon: Icon(
                          _linkCopied
                              ? Icons.check_rounded
                              : Icons.copy_rounded,
                          size: 15,
                          color: _linkCopied
                              ? palette.success
                              : palette.textMuted,
                        ),
                        label: Text(
                          _linkCopied ? 'Link Copied' : 'Copy Invite Link',
                          style: TextStyle(
                            color: _linkCopied
                                ? palette.success
                                : palette.textMuted,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              top: 12,
              right: 16,
              child: Builder(
                builder: (pillCtx) => Material(
                  color: palette.card,
                  shape: StadiumBorder(side: BorderSide(color: palette.border)),
                  child: InkWell(
                    customBorder: const StadiumBorder(),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      AppThemeService.instance.toggleWithReveal(
                        origin: AppThemeService.originForContext(pillCtx),
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 340),
                            switchInCurve: Curves.easeOutBack,
                            transitionBuilder: (child, anim) =>
                                RotationTransition(
                                  turns: Tween<double>(
                                    begin: 0.82,
                                    end: 1.0,
                                  ).animate(anim),
                                  child: ScaleTransition(
                                    scale: anim,
                                    child: child,
                                  ),
                                ),
                            child: Icon(
                              isLight
                                  ? Icons.light_mode_rounded
                                  : Icons.dark_mode_rounded,
                              key: ValueKey<bool>(isLight),
                              size: 16,
                              color: palette.accentInk,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            isLight ? 'White' : 'Dark',
                            style: TextStyle(
                              color: palette.textPrimary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeroIcon(_ConnectPalette palette) {
    return Container(
      width: 82,
      height: 82,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: palette.accent.withValues(alpha: 0.14),
        border: Border.all(
          color: _waitingForTelegram ? palette.accent : palette.border,
          width: 1.5,
        ),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (_waitingForTelegram)
            SizedBox(
              width: 70,
              height: 70,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: palette.accent,
              ),
            ),
          Icon(
            Icons.send_rounded,
            color: palette.accentInk,
            size: 32,
          ),
        ],
      ),
    );
  }

  Widget _buildStepsCard(_ConnectPalette palette) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        children: [
          _AuthStepRow(
            palette: palette,
            step: '1',
            title: 'Open Telegram',
            subtitle: 'Tap the button below to launch the bot',
            isActive: !_waitingForTelegram,
            isDone: _waitingForTelegram,
          ),
          const SizedBox(height: 16),
          _AuthStepRow(
            palette: palette,
            step: '2',
            title: 'Tap Start',
            subtitle: 'Press Start inside the bot chat',
            isActive: _waitingForTelegram,
            isDone: false,
          ),
          const SizedBox(height: 16),
          _AuthStepRow(
            palette: palette,
            step: '3',
            title: 'Return to MRDb',
            subtitle: 'Your account connects automatically',
            isActive: false,
            isDone: false,
          ),
        ],
      ),
    );
  }

  Widget _buildStatusBanner(_ConnectPalette palette) {
    final color = _isError ? palette.error : palette.accent;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          if (_isError)
            Icon(Icons.error_outline_rounded, color: color, size: 18)
          else
            SizedBox(
              width: 15,
              height: 15,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: color,
              ),
            ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _statusMessage!,
              style: TextStyle(
                color: palette.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w500,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AuthStepRow extends StatelessWidget {
  final _ConnectPalette palette;
  final String step;
  final String title;
  final String subtitle;
  final bool isActive;
  final bool isDone;

  const _AuthStepRow({
    required this.palette,
    required this.step,
    required this.title,
    required this.subtitle,
    required this.isActive,
    required this.isDone,
  });

  @override
  Widget build(BuildContext context) {
    final badgeBg = isDone
        ? palette.success
        : isActive
            ? palette.accent
            : palette.stepIdleBg;
    final badgeBorder = isDone
        ? palette.success
        : isActive
            ? palette.accent
            : palette.stepIdleBorder;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 26,
          height: 26,
          margin: const EdgeInsets.only(top: 1),
          decoration: BoxDecoration(
            color: badgeBg,
            shape: BoxShape.circle,
            border: Border.all(color: badgeBorder),
          ),
          child: Center(
            child: isDone
                ? const Icon(
                    Icons.check_rounded,
                    size: 15,
                    color: Colors.white,
                  )
                : Text(
                    step,
                    style: TextStyle(
                      color: isActive ? palette.accentFg : palette.textMuted,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: isActive || isDone
                      ? palette.textPrimary
                      : palette.textPrimary.withValues(alpha: 0.85),
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  color: palette.textSecondary,
                  fontSize: 12.5,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
