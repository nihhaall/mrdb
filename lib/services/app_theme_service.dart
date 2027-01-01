import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Shared adaptive color tokens for MRDb Pure Dark and Pure White (Light) modes
/// paired with Cinema Gold primary accents and Pure Dark/White secondary actions.
@immutable
class AppPalette {
  final bool isLight;
  final Color bg;
  final Color surface;
  final Color surfaceElevated;
  final Color border;
  final Color divider;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color accent;
  final Color accentForeground;
  final Color accentInk;
  final Color secondary;
  final Color secondaryForeground;
  final Color upcomingAccent;
  final Color telegramBlue;
  final Color danger;
  final Color warning;
  final Color navBg;
  final Color shimmerBase;
  final Color shimmerHighlight;

  const AppPalette({
    required this.isLight,
    required this.bg,
    required this.surface,
    required this.surfaceElevated,
    required this.border,
    required this.divider,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.accent,
    required this.accentForeground,
    required this.accentInk,
    required this.secondary,
    required this.secondaryForeground,
    required this.upcomingAccent,
    required this.telegramBlue,
    required this.danger,
    required this.warning,
    required this.navBg,
    required this.shimmerBase,
    required this.shimmerHighlight,
  });

  static const AppPalette dark = AppPalette(
    isLight: false,
    bg: Color(0xFF000000),
    surface: Color(0xFF101012),
    surfaceElevated: Color(0xFF1A1A1E),
    border: Color(0xFF26262C),
    divider: Color(0xFF1D1D22),
    textPrimary: Color(0xFFFFFFFF),
    textSecondary: Color(0xFFB4B4BE),
    textMuted: Color(0xFF7D7D87),
    accent: Color(0xFFF5B800),
    accentForeground: Color(0xFF000000),
    accentInk: Color(0xFFF5B800),
    secondary: Color(0xFFFFFFFF),
    secondaryForeground: Color(0xFF000000),
    upcomingAccent: Color(0xFFFF8A00),
    telegramBlue: Color(0xFF29B6F6),
    danger: Color(0xFFFF5A5F),
    warning: Color(0xFFF5B800),
    navBg: Color(0xFF0C0C0E),
    shimmerBase: Color(0xFF141418),
    shimmerHighlight: Color(0xFF222228),
  );

  static const AppPalette light = AppPalette(
    isLight: true,
    bg: Color(0xFFF6F4EE),
    surface: Color(0xFFFFFDF8),
    surfaceElevated: Color(0xFFEEECE4),
    border: Color(0xFFE3DFD3),
    divider: Color(0xFFE8E4D9),
    textPrimary: Color(0xFF141416),
    textSecondary: Color(0xFF55524B),
    textMuted: Color(0xFF77736A),
    accent: Color(0xFFF2B705),
    accentForeground: Color(0xFF141416),
    accentInk: Color(0xFF8F6200),
    secondary: Color(0xFF141416),
    secondaryForeground: Color(0xFFFFFDF8),
    upcomingAccent: Color(0xFFD97706),
    telegramBlue: Color(0xFF0284C7),
    danger: Color(0xFFDC2626),
    warning: Color(0xFFB45309),
    navBg: Color(0xFFFFFDF8),
    shimmerBase: Color(0xFFE8E4DA),
    shimmerHighlight: Color(0xFFF5F2EA),
  );

  static AppPalette of(BuildContext context) {
    return Theme.of(context).brightness == Brightness.light ? light : dark;
  }
}

/// Persists and broadcasts the user's Dark / White (Light) theme choice.
class AppThemeService {
  AppThemeService._();
  static final AppThemeService instance = AppThemeService._();

  static const String _prefKey = 'mrdb_theme_mode_v1';

  final ValueNotifier<ThemeMode> themeModeNotifier = ValueNotifier<ThemeMode>(
    ThemeMode.dark,
  );
  Future<void> Function(ThemeMode mode, Offset? origin)? _revealHandler;

  ThemeMode get themeMode => themeModeNotifier.value;
  bool get isLight => themeModeNotifier.value == ThemeMode.light;
  bool get isDark => !isLight;

  /// Returns the global screen center of [context]'s render box, used to
  /// anchor the circular reveal wave on the tapped theme toggle.
  static Offset? originForContext(BuildContext context) {
    final renderObject = context.findRenderObject();
    if (renderObject is RenderBox &&
        renderObject.hasSize &&
        renderObject.attached) {
      return renderObject.localToGlobal(renderObject.size.center(Offset.zero));
    }
    return null;
  }

  void registerRevealHandler(
    Future<void> Function(ThemeMode mode, Offset? origin)? handler,
  ) {
    _revealHandler = handler;
  }

  /// Switches to [mode] with a smooth radial reveal from [origin] when
  /// [ThemeRevealScope] is mounted, falling back directly to [setThemeMode].
  Future<void> switchWithReveal(ThemeMode mode, {Offset? origin}) async {
    final normalized = mode == ThemeMode.light
        ? ThemeMode.light
        : ThemeMode.dark;
    if (themeModeNotifier.value == normalized) return;
    final handler = _revealHandler;
    if (handler != null) {
      await handler(normalized, origin);
    } else {
      await setThemeMode(normalized);
    }
  }

  Future<void> toggleWithReveal({Offset? origin}) {
    return switchWithReveal(
      isLight ? ThemeMode.dark : ThemeMode.light,
      origin: origin,
    );
  }

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_prefKey);
      if (saved == 'light') {
        themeModeNotifier.value = ThemeMode.light;
      } else {
        themeModeNotifier.value = ThemeMode.dark;
      }
    } catch (_) {
      themeModeNotifier.value = ThemeMode.dark;
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    final normalized = mode == ThemeMode.light
        ? ThemeMode.light
        : ThemeMode.dark;
    if (themeModeNotifier.value == normalized) return;
    themeModeNotifier.value = normalized;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _prefKey,
        normalized == ThemeMode.light ? 'light' : 'dark',
      );
    } catch (_) {}
  }

  Future<void> toggle() {
    return setThemeMode(isLight ? ThemeMode.dark : ThemeMode.light);
  }

  static SystemUiOverlayStyle overlayStyleFor(Brightness brightness) {
    final isLight = brightness == Brightness.light;
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isLight ? Brightness.dark : Brightness.light,
      statusBarBrightness: isLight ? Brightness.light : Brightness.dark,
      systemNavigationBarColor: isLight
          ? AppPalette.light.bg
          : AppPalette.dark.bg,
      systemNavigationBarIconBrightness: isLight
          ? Brightness.dark
          : Brightness.light,
    );
  }

  static ThemeData buildDarkTheme() {
    const p = AppPalette.dark;
    return ThemeData(
      brightness: Brightness.dark,
      useMaterial3: true,
      canvasColor: p.bg,
      scaffoldBackgroundColor: p.bg,
      cardColor: p.surface,
      dividerColor: p.divider,
      colorScheme: ColorScheme.dark(
        surface: p.surface,
        primary: p.accent,
        onPrimary: p.accentForeground,
        secondary: p.secondary,
        onSecondary: p.secondaryForeground,
        onSurface: p.textPrimary,
        outline: p.border,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.transparent,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: p.bg,
        foregroundColor: p.textPrimary,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        systemOverlayStyle: overlayStyleFor(Brightness.dark),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          color: p.textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
        contentTextStyle: TextStyle(color: p.textSecondary, fontSize: 14),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: p.surfaceElevated,
        contentTextStyle: TextStyle(color: p.textPrimary),
      ),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: ZoomPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        },
      ),
    );
  }

  static ThemeData buildLightTheme() {
    const p = AppPalette.light;
    return ThemeData(
      brightness: Brightness.light,
      useMaterial3: true,
      canvasColor: p.bg,
      scaffoldBackgroundColor: p.bg,
      cardColor: p.surface,
      dividerColor: p.divider,
      colorScheme: ColorScheme.light(
        surface: p.surface,
        primary: p.accent,
        onPrimary: p.accentForeground,
        secondary: p.secondary,
        onSecondary: p.secondaryForeground,
        onSurface: p.textPrimary,
        outline: p.border,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.transparent,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: p.bg,
        foregroundColor: p.textPrimary,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        systemOverlayStyle: overlayStyleFor(Brightness.light),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          color: p.textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
        contentTextStyle: TextStyle(color: p.textSecondary, fontSize: 14),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: p.textPrimary,
        contentTextStyle: const TextStyle(color: Colors.white),
      ),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: ZoomPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        },
      ),
    );
  }
}

/// Hosts an organic water-wave and floating-bubble liquid reveal overlay when
/// switching between Dark and White themes.
class ThemeRevealScope extends StatefulWidget {
  final Widget child;

  const ThemeRevealScope({super.key, required this.child});

  @override
  State<ThemeRevealScope> createState() => _ThemeRevealScopeState();
}

class _ThemeRevealScopeState extends State<ThemeRevealScope>
    with SingleTickerProviderStateMixin {
  final GlobalKey _boundaryKey = GlobalKey();
  late final AnimationController _controller;
  late final Animation<double> _curve;

  ui.Image? _snapshot;
  bool _isRevealing = false;
  bool _toLight = false;
  Offset _origin = Offset.zero;
  int _transitionGen = 0;

  static const List<_BubbleSpec> _bubbles = <_BubbleSpec>[
    _BubbleSpec(
      angle: 0.14,
      radialBias: 0.96,
      radius: 16.0,
      drift: 32.0,
      phase: 0.3,
    ),
    _BubbleSpec(
      angle: 0.48,
      radialBias: 0.64,
      radius: 11.0,
      drift: 22.0,
      phase: 1.7,
    ),
    _BubbleSpec(
      angle: 0.82,
      radialBias: 1.03,
      radius: 10.5,
      drift: 20.0,
      phase: 1.2,
    ),
    _BubbleSpec(
      angle: 1.15,
      radialBias: 0.42,
      radius: 13.5,
      drift: 24.0,
      phase: 2.9,
    ),
    _BubbleSpec(
      angle: 1.44,
      radialBias: 0.88,
      radius: 21.0,
      drift: 36.0,
      phase: 2.1,
    ),
    _BubbleSpec(
      angle: 1.76,
      radialBias: 0.72,
      radius: 8.5,
      drift: 18.0,
      phase: 0.6,
    ),
    _BubbleSpec(
      angle: 2.04,
      radialBias: 1.02,
      radius: 12.5,
      drift: 25.0,
      phase: 3.0,
    ),
    _BubbleSpec(
      angle: 2.34,
      radialBias: 0.54,
      radius: 15.0,
      drift: 29.0,
      phase: 1.4,
    ),
    _BubbleSpec(
      angle: 2.62,
      radialBias: 0.93,
      radius: 18.0,
      drift: 31.0,
      phase: 0.8,
    ),
    _BubbleSpec(
      angle: 2.94,
      radialBias: 0.36,
      radius: 9.5,
      drift: 17.0,
      phase: 2.4,
    ),
    _BubbleSpec(
      angle: 3.22,
      radialBias: 1.05,
      radius: 10.0,
      drift: 19.0,
      phase: 1.9,
    ),
    _BubbleSpec(
      angle: 3.52,
      radialBias: 0.78,
      radius: 22.5,
      drift: 38.0,
      phase: 2.7,
    ),
    _BubbleSpec(
      angle: 3.84,
      radialBias: 0.90,
      radius: 14.5,
      drift: 26.0,
      phase: 3.5,
    ),
    _BubbleSpec(
      angle: 4.14,
      radialBias: 0.58,
      radius: 11.5,
      drift: 21.0,
      phase: 0.9,
    ),
    _BubbleSpec(
      angle: 4.44,
      radialBias: 1.01,
      radius: 13.0,
      drift: 23.0,
      phase: 3.6,
    ),
    _BubbleSpec(
      angle: 4.74,
      radialBias: 0.82,
      radius: 19.5,
      drift: 34.0,
      phase: 1.1,
    ),
    _BubbleSpec(
      angle: 5.04,
      radialBias: 0.46,
      radius: 9.0,
      drift: 18.0,
      phase: 3.9,
    ),
    _BubbleSpec(
      angle: 5.34,
      radialBias: 1.04,
      radius: 11.5,
      drift: 22.0,
      phase: 2.5,
    ),
    _BubbleSpec(
      angle: 5.64,
      radialBias: 0.69,
      radius: 16.5,
      drift: 28.0,
      phase: 0.2,
    ),
    _BubbleSpec(
      angle: 5.96,
      radialBias: 0.94,
      radius: 14.0,
      drift: 25.0,
      phase: 1.5,
    ),
    _BubbleSpec(
      angle: 0.31,
      radialBias: 0.84,
      radius: 7.5,
      drift: 16.0,
      phase: 3.1,
    ),
    _BubbleSpec(
      angle: 1.62,
      radialBias: 0.97,
      radius: 12.0,
      drift: 24.0,
      phase: 2.2,
    ),
    _BubbleSpec(
      angle: 2.78,
      radialBias: 0.67,
      radius: 8.5,
      drift: 17.0,
      phase: 2.8,
    ),
    _BubbleSpec(
      angle: 3.98,
      radialBias: 0.74,
      radius: 13.0,
      drift: 27.0,
      phase: 0.7,
    ),
    _BubbleSpec(
      angle: 5.18,
      radialBias: 0.87,
      radius: 15.0,
      drift: 29.0,
      phase: 3.3,
    ),
    _BubbleSpec(
      angle: 6.12,
      radialBias: 0.50,
      radius: 10.0,
      drift: 20.0,
      phase: 1.8,
    ),
  ];

  @override
  void initState() {
    super.initState();
    _controller =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 1150),
        )..addStatusListener((status) {
          if (status == AnimationStatus.completed) {
            _clearReveal();
          }
        });
    _curve = CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic);
    AppThemeService.instance.registerRevealHandler(_handleRevealSwitch);
  }

  void _clearReveal() {
    final old = _snapshot;
    _snapshot = null;
    old?.dispose();
    if (mounted) {
      setState(() => _isRevealing = false);
    } else {
      _isRevealing = false;
    }
  }

  @override
  void dispose() {
    if (identical(
      AppThemeService.instance._revealHandler,
      _handleRevealSwitch,
    )) {
      AppThemeService.instance.registerRevealHandler(null);
    }
    _controller.dispose();
    _snapshot?.dispose();
    _snapshot = null;
    super.dispose();
  }

  Future<ui.Image?> _captureBoundary(int gen) async {
    final boundaryObject = _boundaryKey.currentContext?.findRenderObject();
    final RenderRepaintBoundary? boundary =
        boundaryObject is RenderRepaintBoundary ? boundaryObject : null;
    if (boundary == null || !boundary.attached || !boundary.hasSize) {
      return null;
    }

    if (boundary.debugNeedsPaint) {
      // Wait cleanly for the in-flight frame (e.g. button ripple) to finish
      // painting so `debugNeedsPaint` clears before snapshotting.
      final painted = Completer<void>();
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!painted.isCompleted) painted.complete();
      });
      SchedulerBinding.instance.ensureVisualUpdate();
      await painted.future;
      if (!mounted || gen != _transitionGen || !boundary.attached) {
        return null;
      }
    }

    if (boundary.debugNeedsPaint) return null;
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 2.0);
    try {
      return boundary.toImageSync(pixelRatio: dpr);
    } catch (_) {
      return null;
    }
  }

  Offset _resolveLocalOrigin(Offset? globalOrigin, Size size) {
    final fallback = Offset(size.width * 0.84, size.height * 0.14);
    if (globalOrigin == null) return fallback;
    final scopeBox = context.findRenderObject();
    if (scopeBox is RenderBox && scopeBox.hasSize && scopeBox.attached) {
      return scopeBox.globalToLocal(globalOrigin);
    }
    return globalOrigin;
  }

  Future<void> _handleRevealSwitch(ThemeMode target, Offset? origin) async {
    final gen = ++_transitionGen;
    final captured = await _captureBoundary(gen);
    if (!mounted || gen != _transitionGen) {
      captured?.dispose();
      return;
    }

    final size = MediaQuery.sizeOf(context);
    final oldSnapshot = _snapshot;
    _controller.stop();
    _controller.reset();
    setState(() {
      _snapshot = captured;
      _isRevealing = true;
      _toLight = target == ThemeMode.light;
      _origin = _resolveLocalOrigin(origin, size);
    });
    oldSnapshot?.dispose();

    unawaited(AppThemeService.instance.setThemeMode(target));
    if (!mounted || gen != _transitionGen) return;
    await _controller.forward(from: 0.0);
  }

  @override
  Widget build(BuildContext context) {
    final snap = _snapshot;
    final showOverlay = _isRevealing || snap != null;
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(key: _boundaryKey, child: widget.child),
        if (showOverlay)
          Positioned.fill(
            key: const ValueKey<String>('theme_liquid_reveal_overlay'),
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _curve,
                builder: (_, _) {
                  return CustomPaint(
                    painter: _LiquidBubbleRevealPainter(
                      image: snap,
                      progress: _curve.value,
                      origin: _origin,
                      toLight: _toLight,
                      bubbles: _bubbles,
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }
}

@immutable
class _BubbleSpec {
  final double angle;
  final double radialBias;
  final double radius;
  final double drift;
  final double phase;

  const _BubbleSpec({
    required this.angle,
    required this.radialBias,
    required this.radius,
    required this.drift,
    required this.phase,
  });
}

class _LiquidBubbleRevealPainter extends CustomPainter {
  final ui.Image? image;
  final double progress;
  final Offset origin;
  final bool toLight;
  final List<_BubbleSpec> bubbles;

  const _LiquidBubbleRevealPainter({
    required this.image,
    required this.progress,
    required this.origin,
    required this.toLight,
    required this.bubbles,
  });

  static const int _waveSteps = 72;

  static double _maxCornerDistance(Offset origin, Size size) {
    final dx = math.max(origin.dx, size.width - origin.dx);
    final dy = math.max(origin.dy, size.height - origin.dy);
    return math.sqrt(dx * dx + dy * dy);
  }

  Path _buildOrganicWavePath(
    double baseRadius,
    double waveAmplitude,
    double phaseShift,
  ) {
    final points = List<Offset>.generate(_waveSteps, (i) {
      final theta = (i / _waveSteps) * math.pi * 2.0;
      final w1 = math.sin(6.0 * theta + phaseShift * 8.5) * 0.48;
      final w2 = math.cos(10.0 * theta - phaseShift * 12.0) * 0.30;
      final w3 = math.sin(3.0 * theta + phaseShift * 4.5) * 0.22;
      final r = math.max(0.0, baseRadius + waveAmplitude * (w1 + w2 + w3));
      return Offset(
        origin.dx + math.cos(theta) * r,
        origin.dy + math.sin(theta) * r,
      );
    }, growable: false);

    final path = Path();
    final firstMid = Offset(
      (points.last.dx + points.first.dx) * 0.5,
      (points.last.dy + points.first.dy) * 0.5,
    );
    path.moveTo(firstMid.dx, firstMid.dy);
    for (int i = 0; i < _waveSteps; i++) {
      final curr = points[i];
      final next = points[(i + 1) % _waveSteps];
      final mid = Offset((curr.dx + next.dx) * 0.5, (curr.dy + next.dy) * 0.5);
      path.quadraticBezierTo(curr.dx, curr.dy, mid.dx, mid.dy);
    }
    path.close();
    return path;
  }

  void _paintBubble(
    Canvas canvas,
    Offset center,
    double radius,
    double opacity,
    Color goldColor,
    Color aquaColor,
  ) {
    if (radius <= 0.8 || opacity <= 0.01) return;

    final bodyGradient = ui.Gradient.radial(
      center + Offset(-radius * 0.25, -radius * 0.25),
      radius * 1.15,
      [
        Colors.white.withValues(alpha: 0.04 * opacity),
        aquaColor.withValues(alpha: 0.14 * opacity),
        goldColor.withValues(alpha: 0.28 * opacity),
      ],
      const [0.0, 0.65, 1.0],
    );
    canvas.drawCircle(center, radius, Paint()..shader = bodyGradient);

    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = (toLight
                ? Color.lerp(aquaColor, goldColor, 0.35)!
                : Color.lerp(aquaColor, Colors.white, 0.45)!)
            .withValues(alpha: 0.78 * opacity),
    );

    final highlightRadius = math.max(1.2, radius * 0.24);
    final highlightOffset = Offset(-radius * 0.36, -radius * 0.36);
    canvas.drawCircle(
      center + highlightOffset,
      highlightRadius,
      Paint()..color = Colors.white.withValues(alpha: 0.88 * opacity),
    );

    if (radius >= 9.0) {
      canvas.drawCircle(
        center + Offset(radius * 0.34, radius * 0.36),
        math.max(0.9, radius * 0.11),
        Paint()..color = goldColor.withValues(alpha: 0.75 * opacity),
      );
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final maxRadius = _maxCornerDistance(origin, size) * 1.18;
    final baseRadius = (maxRadius * progress).clamp(0.0, maxRadius);
    final waveEnvelope = math.sin(
      math.pi * math.pow((progress / 0.96).clamp(0.0, 1.0), 0.55),
    );
    final waveAmp = math.min(36.0, baseRadius * 0.30) * waveEnvelope;
    final wavePath = _buildOrganicWavePath(baseRadius, waveAmp, progress);

    final goldColor = toLight
        ? AppPalette.light.accent
        : AppPalette.dark.accent;
    final aquaColor = toLight
        ? const Color(0xFF0284C7)
        : const Color(0xFF56CCF2);
    final highlightColor = toLight
        ? const Color(0xFFFFFFFF)
        : const Color(0xFFFFF5CC);

    final fadeOut = (1.0 - ((progress - 0.72) / 0.28).clamp(0.0, 1.0));
    final snap = image;

    if (snap != null) {
      canvas.save();
      final clipPath = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addPath(wavePath, Offset.zero);
      canvas.clipPath(clipPath);
      final src = Rect.fromLTWH(
        0,
        0,
        snap.width.toDouble(),
        snap.height.toDouble(),
      );
      canvas.drawImageRect(snap, src, Offset.zero & size, Paint());
      canvas.restore();

      // Subtle aquatic caustic tint inside the spreading water wave so the
      // entire revealed screen feels submerged in liquid before settling clear.
      if (baseRadius > 4.0 && fadeOut > 0.01) {
        canvas.drawPath(
          wavePath,
          Paint()
            ..shader = ui.Gradient.radial(
              origin,
              math.max(12.0, baseRadius),
              [
                aquaColor.withValues(alpha: 0.02 * fadeOut),
                aquaColor.withValues(alpha: 0.09 * fadeOut),
                goldColor.withValues(alpha: 0.16 * fadeOut),
              ],
              const [0.0, 0.72, 1.0],
            ),
        );
      }
    } else if (progress < 0.99 && baseRadius > 4.0) {
      // Fallback liquid bubble sheet covering the full screen if snapshot
      // capture was unavailable on this frame.
      final sheetAlpha = fadeOut * 0.72;
      canvas.drawPath(
        wavePath,
        Paint()
          ..shader = ui.Gradient.radial(
            origin,
            math.max(16.0, baseRadius),
            [
              (toLight ? AppPalette.light.bg : AppPalette.dark.bg).withValues(
                alpha: sheetAlpha * 0.55,
              ),
              aquaColor.withValues(alpha: sheetAlpha * 0.35),
              goldColor.withValues(alpha: sheetAlpha * 0.42),
            ],
            const [0.0, 0.68, 1.0],
          ),
      );
    }

    if (fadeOut > 0.01 && baseRadius > 2.0) {
      // Outer fluid refraction glow along the full-screen meniscus.
      canvas.drawPath(
        wavePath,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 20.0
          ..color = Color.lerp(
            aquaColor,
            goldColor,
            0.45,
          )!.withValues(alpha: 0.30 * fadeOut)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
      );

      // Luminous primary liquid wave crest.
      canvas.drawPath(
        wavePath,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4.0
          ..color = Color.lerp(
            aquaColor,
            goldColor,
            0.52,
          )!.withValues(alpha: 0.90 * fadeOut),
      );

      // Glossy specular water meniscus gleam.
      canvas.drawPath(
        wavePath,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = highlightColor.withValues(alpha: 0.85 * fadeOut),
      );

      // Three trailing concentric water pond ripples echoing across the screen.
      for (final lag in const [0.80, 0.60, 0.40]) {
        final rippleR = baseRadius * lag;
        if (rippleR > 12.0) {
          final ripplePath = _buildOrganicWavePath(
            rippleR,
            waveAmp * 0.48 * lag,
            progress * 0.9 + lag,
          );
          canvas.drawPath(
            ripplePath,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.8 * lag + 0.6
              ..color = aquaColor.withValues(alpha: 0.44 * fadeOut * lag),
          );
        }
      }

      // Drop-impact splash ring near the tap origin during launch.
      if (progress < 0.42) {
        final dropProgress = (progress / 0.42).clamp(0.0, 1.0);
        final dropAlpha = 1.0 - dropProgress;
        canvas.drawCircle(
          origin,
          8.0 + 62.0 * dropProgress,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.6 * dropAlpha + 0.8
            ..color = goldColor.withValues(alpha: 0.78 * dropAlpha),
        );
      }

      // Floating 3D glossy water bubbles across the full expanding liquid pool.
      for (final b in bubbles) {
        final sway = math.sin(progress * 8.5 + b.phase) * 10.0;
        final radialDist = baseRadius * b.radialBias;
        final cx =
            origin.dx +
            math.cos(b.angle) * radialDist +
            math.cos(b.angle + math.pi * 0.5) * sway;
        final cy =
            origin.dy + math.sin(b.angle) * radialDist - b.drift * progress;
        final scale = math.sin(math.pi * progress.clamp(0.0, 1.0));
        _paintBubble(
          canvas,
          Offset(cx, cy),
          b.radius * (0.48 + 0.78 * scale),
          fadeOut * (0.62 + 0.38 * scale),
          goldColor,
          aquaColor,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _LiquidBubbleRevealPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.origin != origin ||
        oldDelegate.image != image ||
        oldDelegate.toLight != toLight;
  }
}
