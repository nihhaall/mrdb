import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mrdb/home/navs/about.dart';
import 'package:mrdb/services/app_theme_service.dart';
import 'package:mrdb/services/telegram_auth_service.dart';
import 'package:mrdb/widgets/telegram_connect_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('buildTelegramConnectUri builds deep link for @FileToSpeedLink_Bot', () {
    final uri = TelegramAuthService.buildTelegramConnectUri('mrdb_abc123');
    expect(
      uri.toString(),
      'https://t.me/FileToSpeedLink_Bot?start=connect_mrdb_abc123',
    );
  });

  test('TelegramUserSession formats userDocId and displayName', () {
    final session = TelegramUserSession(
      telegramUserId: 987654321,
      authToken: 'tok_xyz',
      username: 'nihal_dev',
      firstName: 'Nihal',
      connectedAt: DateTime(2026, 12, 29),
    );
    expect(session.userDocId, '987654321');
    expect(session.displayName, '@nihal_dev');

    final restored = TelegramUserSession.fromJson(session.toJson());
    expect(restored.telegramUserId, 987654321);
    expect(restored.authToken, 'tok_xyz');
    expect(restored.userDocId, '987654321');
  });

  test('loadSession removes legacy device-ID auth keys and loads Telegram session', () async {
    SharedPreferences.setMockInitialValues({
      'phone': ['Brand', 'Model', '14', 'OLD_ANDROID_ID'],
      'phone_synced_id': 'OLD_ANDROID_ID',
      'clientId': 'OLD_CLIENT_ID',
      'telegram_auth_session_v1': jsonEncode({
        'telegram_user_id': 11223344,
        'auth_token': 'tg_auth_token_1',
        'username': 'cinephile',
        'is_owner': false,
        'connected_at': '2026-12-29T10:00:00.000',
      }),
    });

    final loaded = await TelegramAuthService.instance.loadSession();
    expect(loaded, isNotNull);
    expect(loaded!.telegramUserId, 11223344);
    expect(loaded.userDocId, '11223344');

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('phone'), isNull);
    expect(prefs.getString('phone_synced_id'), isNull);
    expect(prefs.getString('clientId'), isNull);

    await TelegramAuthService.instance.disconnect();
    expect(TelegramAuthService.instance.isAuthenticated, isFalse);
  });

  testWidgets('TelegramConnectPage renders onboarding UI without overflow on compact screen', (tester) async {
    tester.view.physicalSize = const Size(320, 560);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    await AppThemeService.instance.setThemeMode(ThemeMode.dark);

    await tester.pumpWidget(
      ValueListenableBuilder<ThemeMode>(
        valueListenable: AppThemeService.instance.themeModeNotifier,
        builder: (_, mode, _) => MaterialApp(
          theme: AppThemeService.buildLightTheme(),
          darkTheme: AppThemeService.buildDarkTheme(),
          themeMode: mode,
          home: const TelegramConnectPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Connect Telegram'), findsOneWidget);
    expect(find.text('Open Telegram'), findsNWidgets(2));
    expect(find.text('Copy Invite Link'), findsOneWidget);
    expect(find.text('Dark'), findsOneWidget);

    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(AppThemeService.instance.themeMode, ThemeMode.light);
    expect(find.text('White'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await AppThemeService.instance.setThemeMode(ThemeMode.dark);
  });

  testWidgets('Account page renders clean grouped UI without overflow', (tester) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({
      'telegram_auth_session_v1': jsonEncode({
        'telegram_user_id': 55667788,
        'auth_token': 'tok_account_ui',
        'username': 'nihal_user',
        'first_name': 'Nihal',
        'is_owner': false,
        'connected_at': '2026-12-29T10:00:00.000',
      }),
    });
    await TelegramAuthService.instance.loadSession();
    await AppThemeService.instance.setThemeMode(ThemeMode.dark);

    await tester.pumpWidget(
      ProviderScope(
        child: ValueListenableBuilder<ThemeMode>(
          valueListenable: AppThemeService.instance.themeModeNotifier,
          builder: (_, mode, _) => MaterialApp(
            theme: AppThemeService.buildLightTheme(),
            darkTheme: AppThemeService.buildDarkTheme(),
            themeMode: mode,
            home: const About(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(tester.takeException(), isNull);
    expect(find.text('Account'), findsOneWidget);
    expect(find.text('@nihal_user'), findsOneWidget);
    expect(find.text('Dark'), findsOneWidget);
    expect(find.text('White'), findsOneWidget);
    expect(find.text('My Telegram Files'), findsOneWidget);
    expect(find.text('Downloads'), findsOneWidget);
    expect(find.text('App Updates'), findsOneWidget);
    expect(find.text('About MRDb'), findsNothing);

    await tester.tap(find.text('White'));
    await tester.pumpAndSettle();
    expect(AppThemeService.instance.themeMode, ThemeMode.light);
    expect(tester.takeException(), isNull);
    await AppThemeService.instance.setThemeMode(ThemeMode.dark);
  });

  testWidgets('ThemeRevealScope animates Dark and White switches cleanly',
      (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'telegram_auth_session_v1': jsonEncode({
        'telegram_user_id': 778899,
        'auth_token': 'tg_tok_theme',
        'username': 'nihal_user',
        'first_name': 'Nihal',
        'is_owner': false,
        'connected_at': '2026-12-29T10:00:00.000',
      }),
    });
    await TelegramAuthService.instance.loadSession();
    await AppThemeService.instance.setThemeMode(ThemeMode.dark);

    await tester.pumpWidget(
      ProviderScope(
        child: ValueListenableBuilder<ThemeMode>(
          valueListenable: AppThemeService.instance.themeModeNotifier,
          builder: (context, mode, _) {
            return MaterialApp(
              themeMode: mode,
              theme: AppThemeService.buildLightTheme(),
              darkTheme: AppThemeService.buildDarkTheme(),
              themeAnimationDuration: Duration.zero,
              builder: (context, child) =>
                  ThemeRevealScope(child: child ?? const SizedBox.shrink()),
              home: const About(),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('theme_liquid_reveal_overlay')),
      findsNothing,
    );

    await tester.ensureVisible(find.text('White'));
    await tester.tap(find.text('White'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(
      find.byKey(const ValueKey<String>('theme_liquid_reveal_overlay')),
      findsOneWidget,
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('theme_liquid_reveal_overlay')),
      findsNothing,
    );
    expect(AppThemeService.instance.themeMode, ThemeMode.light);

    await tester.ensureVisible(find.text('Dark'));
    await tester.tap(find.text('Dark'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(
      find.byKey(const ValueKey<String>('theme_liquid_reveal_overlay')),
      findsOneWidget,
    );
    await tester.pumpAndSettle();
    expect(AppThemeService.instance.themeMode, ThemeMode.dark);
    expect(tester.takeException(), isNull);
  });
}
