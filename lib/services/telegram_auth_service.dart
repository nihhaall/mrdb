import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:mrdb/constens/keys.dart';
import 'package:mrdb/services/network_service.dart';
import 'package:mrdb/services/telegram_stream_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

@immutable
class TelegramUserSession {
  final int telegramUserId;
  final String authToken;
  final String? username;
  final String? firstName;
  final bool isOwner;
  final DateTime connectedAt;

  const TelegramUserSession({
    required this.telegramUserId,
    required this.authToken,
    this.username,
    this.firstName,
    this.isOwner = false,
    required this.connectedAt,
  });

  /// Firestore document ID in [AppConstants.tgUsersCollection].
  String get userDocId => '$telegramUserId';

  String get displayName {
    final uname = username?.trim() ?? '';
    if (uname.isNotEmpty) {
      return uname.startsWith('@') ? uname : '@$uname';
    }
    final fname = firstName?.trim() ?? '';
    if (fname.isNotEmpty) return fname;
    return 'Telegram #$telegramUserId';
  }

  Map<String, dynamic> toJson() => {
        'telegram_user_id': telegramUserId,
        'auth_token': authToken,
        'username': username,
        'first_name': firstName,
        'is_owner': isOwner,
        'connected_at': connectedAt.toIso8601String(),
      };

  factory TelegramUserSession.fromJson(Map<String, dynamic> json) {
    final rawId = json['telegram_user_id'];
    final tgId =
        rawId is int ? rawId : int.tryParse((rawId ?? '').toString()) ?? 0;
    return TelegramUserSession(
      telegramUserId: tgId,
      authToken: (json['auth_token'] ?? '').toString().trim(),
      username: json['username']?.toString().trim(),
      firstName: json['first_name']?.toString().trim(),
      isOwner: json['is_owner'] == true,
      connectedAt:
          DateTime.tryParse((json['connected_at'] ?? '').toString()) ??
              DateTime.now(),
    );
  }
}

@immutable
class TelegramLinkCheckResult {
  final bool connected;
  final TelegramUserSession? session;
  final bool endpointUnsupported;
  final String? errorMessage;

  const TelegramLinkCheckResult({
    required this.connected,
    this.session,
    this.endpointUnsupported = false,
    this.errorMessage,
  });
}

/// Manages first-time and persistent Telegram bot authentication (replacing
/// legacy Android device-ID authentication).
class TelegramAuthService {
  TelegramAuthService._();
  static final TelegramAuthService instance = TelegramAuthService._();

  static const String defaultBotUsername = 'FileToSpeedLink_Bot';
  static const String _prefSessionKey = 'telegram_auth_session_v1';
  static const String _prefPendingTokenKey = 'telegram_pending_link_token_v1';

  final ValueNotifier<TelegramUserSession?> sessionNotifier =
      ValueNotifier<TelegramUserSession?>(null);

  TelegramUserSession? get currentSession => sessionNotifier.value;
  bool get isAuthenticated =>
      sessionNotifier.value != null &&
      sessionNotifier.value!.telegramUserId > 0;
  bool get isOwner => currentSession?.isOwner == true;

  static String generateLinkToken() {
    final rng = Random.secure();
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final buf = StringBuffer('mrdb_');
    for (var i = 0; i < 20; i++) {
      buf.write(chars[rng.nextInt(chars.length)]);
    }
    return buf.toString();
  }

  static Uri buildTelegramConnectUri(
    String token, {
    String botUsername = defaultBotUsername,
  }) {
    final cleanBot = botUsername.trim().replaceFirst(RegExp(r'^@+'), '');
    final bot = cleanBot.isEmpty ? defaultBotUsername : cleanBot;
    return Uri.https('t.me', '/$bot', {'start': 'connect_$token'});
  }

  Future<TelegramUserSession?> loadSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // Clean up legacy device-ID / client-ID auth keys.
      await prefs.remove('phone');
      await prefs.remove('phone_synced_id');
      await prefs.remove('clientId');
      await prefs.remove('client_id');
      await prefs.remove('is_owner');

      final raw = prefs.getString(_prefSessionKey);
      if (raw == null || raw.isEmpty) {
        sessionNotifier.value = null;
        return null;
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final session = TelegramUserSession.fromJson(
          Map<String, dynamic>.from(decoded),
        );
        if (session.telegramUserId > 0 && session.authToken.isNotEmpty) {
          sessionNotifier.value = session;
          return session;
        }
      }
    } catch (_) {}
    sessionNotifier.value = null;
    return null;
  }

  Future<String> getOrCreatePendingToken() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_prefPendingTokenKey)?.trim() ?? '';
    if (existing.isNotEmpty) return existing;
    final token = generateLinkToken();
    await prefs.setString(_prefPendingTokenKey, token);
    return token;
  }

  Future<void> saveSession(TelegramUserSession session) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefSessionKey, jsonEncode(session.toJson()));
    await prefs.remove(_prefPendingTokenKey);
    await prefs.remove('phone');
    await prefs.remove('phone_synced_id');
    await prefs.remove('clientId');
    await prefs.remove('client_id');
    await prefs.remove('is_owner');
    sessionNotifier.value = session;
  }

  Future<void> disconnect() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefSessionKey);
    await prefs.remove(_prefPendingTokenKey);
    await prefs.remove('phone');
    await prefs.remove('phone_synced_id');
    await prefs.remove('clientId');
    await prefs.remove('client_id');
    await prefs.remove('is_owner');
    sessionNotifier.value = null;
  }

  /// Syncs the Telegram user document and checks owner privilege strictly
  /// from Firestore (`tg_users/<telegramUserId>.owner == true`, default false).
  Future<bool> syncUserProfileAndOwner(TelegramUserSession session) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('is_owner');
    var isOwner = session.isOwner;
    try {
      if (await NetworkService.instance.hasInternet()) {
        final docRef = FirebaseFirestore.instance
            .collection(AppConstants.tgUsersCollection)
            .doc(session.userDocId);
        final snap = await docRef.get().timeout(const Duration(seconds: 5));
        final data = snap.data();
        isOwner = snap.exists && data?['owner'] == true;
        await docRef.set({
          'telegramUserId': session.telegramUserId,
          if (session.username != null && session.username!.isNotEmpty)
            'username': session.username,
          if (session.firstName != null && session.firstName!.isNotEmpty)
            'firstName': session.firstName,
          'displayName': session.displayName,
          'authType': 'telegram',
          if (!snap.exists || data?['owner'] == null) 'owner': false,
          'lastSeenAt': FieldValue.serverTimestamp(),
          if (!snap.exists) 'createdAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true)).timeout(const Duration(seconds: 4));
      }
    } catch (_) {}

    if (isOwner != session.isOwner) {
      final updated = TelegramUserSession(
        telegramUserId: session.telegramUserId,
        authToken: session.authToken,
        username: session.username,
        firstName: session.firstName,
        isOwner: isOwner,
        connectedAt: session.connectedAt,
      );
      await saveSession(updated);
    }
    return isOwner;
  }

  /// Polls the bot server `GET /api/link/status?token=<token>` to check if the
  /// user tapped Start on `@FileToSpeedLink_Bot` with `connect_<token>`.
  Future<TelegramLinkCheckResult> checkLinkStatus(String token) async {
    final cleanToken = token.trim();
    if (cleanToken.isEmpty) {
      return const TelegramLinkCheckResult(
        connected: false,
        errorMessage: 'Missing link token.',
      );
    }

    final hasNet = await NetworkService.instance.hasInternet();
    if (!hasNet) {
      return const TelegramLinkCheckResult(
        connected: false,
        errorMessage: 'No internet connection.',
      );
    }

    final candidates = await TelegramStreamService.instance.candidateBaseUrls();
    var anyUnsupported = false;
    var anyPending = false;
    String? lastError;

    for (final baseUrl in candidates) {
      try {
        final uri = Uri.parse('$baseUrl/api/link/status').replace(
          queryParameters: {'token': cleanToken},
        );
        final res = await NetworkService.instance.client
            .get(uri)
            .timeout(const Duration(seconds: 6));

        if (res.statusCode == 404 || res.statusCode == 405) {
          anyUnsupported = true;
          continue;
        }
        if (res.statusCode == 200) {
          final decoded = jsonDecode(res.body);
          if (decoded is Map) {
            final connected = decoded['connected'] == true;
            if (!connected) {
              anyPending = true;
              continue;
            }
            final tgIdRaw = decoded['telegram_user_id'] ?? decoded['user_id'];
            final tgId = tgIdRaw is int
                ? tgIdRaw
                : int.tryParse((tgIdRaw ?? '').toString()) ?? 0;
            final authToken =
                (decoded['auth_token'] ?? cleanToken).toString().trim();
            if (tgId <= 0) {
              lastError = 'Bot returned invalid Telegram user ID.';
              continue;
            }
            final session = TelegramUserSession(
              telegramUserId: tgId,
              authToken: authToken,
              username: decoded['username']?.toString().trim(),
              firstName: decoded['first_name']?.toString().trim(),
              isOwner: false,
              connectedAt: DateTime.now(),
            );
            await saveSession(session);
            unawaited(syncUserProfileAndOwner(session));
            return TelegramLinkCheckResult(connected: true, session: session);
          }
        }
        if (res.statusCode == 502 || res.statusCode == 503) {
          lastError =
              'Bot server needs the latest update deployed (HTTP ${res.statusCode}).';
        } else {
          lastError = 'Bot server error (HTTP ${res.statusCode})';
        }
      } catch (e) {
        lastError = 'Could not reach bot server.';
      }
    }

    if (anyPending) {
      return const TelegramLinkCheckResult(connected: false);
    }
    if (anyUnsupported && lastError == null) {
      return const TelegramLinkCheckResult(
        connected: false,
        endpointUnsupported: true,
        errorMessage:
            'Bot server needs /api/link/status deployed to verify Telegram links.',
      );
    }
    return TelegramLinkCheckResult(
      connected: false,
      errorMessage: lastError,
    );
  }
}
