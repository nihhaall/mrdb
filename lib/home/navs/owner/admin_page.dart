import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mrdb/home/navs/owner/bot_manager_page.dart';
import 'package:mrdb/home/navs/owner/manage_clients_page.dart';
import 'package:mrdb/home/navs/owner/mongodb_movies_page.dart';
import 'package:mrdb/services/app_theme_service.dart';
import 'package:mrdb/widgets/movie_collection_sheets.dart';

/// Owner-only hub grouping client management and Telegram bot administration.
class AdminPage extends StatelessWidget {
  const AdminPage({super.key});

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Scaffold(
      backgroundColor: palette.bg,
      appBar: AppBar(
        backgroundColor: palette.bg,
        elevation: 0,
        iconTheme: IconThemeData(color: palette.textPrimary),
        title: Row(
          children: [
            Text(
              'Admin',
              style: TextStyle(
                color: palette.textPrimary,
                fontSize: 19,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              Icons.admin_panel_settings_rounded,
              color: palette.warning,
              size: 19,
            ),
          ],
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 28),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: palette.border),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.shield_rounded,
                  color: palette.warning,
                  size: 20,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Owner tools for managing Telegram app users and controlling the FileToLink bot.',
                    style: TextStyle(
                      color: palette.textSecondary,
                      fontSize: 12.5,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _buildAdminTile(
            context: context,
            palette: palette,
            icon: Icons.people_alt_rounded,
            title: 'Manage Telegram Users',
            subtitle: 'View connected Telegram accounts & their liked movies',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ManageClientsPage()),
            ),
          ),
          const SizedBox(height: 12),
          _buildAdminTile(
            context: context,
            palette: palette,
            icon: Icons.smart_toy_rounded,
            title: 'Bot Manager',
            subtitle: 'Track bot users, ban/unban & send broadcasts',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const BotManagerPage()),
            ),
          ),
          const SizedBox(height: 12),
          _buildAdminTile(
            context: context,
            palette: palette,
            icon: Icons.storage_rounded,
            title: 'MongoDB Movies',
            subtitle: 'List all saved movies in MongoDB, delete or clear DB',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const MongoDbMoviesPage()),
            ),
          ),
          const SizedBox(height: 12),
          _buildAdminTile(
            context: context,
            palette: palette,
            icon: Icons.key_rounded,
            title: 'Gemini AI Settings',
            subtitle: 'Set Gemini API key & AI filename prompt preset',
            onTap: () => showAiSettingsDialog(context),
          ),
        ],
      ),
    );
  }

  Widget _buildAdminTile({
    required BuildContext context,
    required AppPalette palette,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () {
        HapticFeedback.lightImpact();
        onTap();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: palette.accent.withValues(alpha: 0.35)),
          boxShadow: [
            BoxShadow(
              color: palette.accent.withValues(alpha: 0.08),
              blurRadius: 14,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: palette.accent.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(icon, color: palette.accent, size: 21),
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
                      fontSize: 14.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: palette.textSecondary,
                      fontSize: 11.8,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.arrow_forward_ios_rounded,
              color: palette.accent,
              size: 14,
            ),
          ],
        ),
      ),
    );
  }
}
