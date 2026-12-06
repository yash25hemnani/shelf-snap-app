import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shelf_snap/core/theme/app_colors.dart';
import 'package:shelf_snap/core/utils/snackbar.dart';
import 'package:shelf_snap/features/announcement/models/announcement.dart';
import 'package:shelf_snap/features/announcement/providers/announcement_provider.dart';
import 'package:url_launcher/url_launcher.dart';

// Top of Home while the admin panel has an announcement switched on: a
// white bordered card with a megaphone, the message, and its link if one
// was given. Closing it hides it until the next app start or a new message.
class AnnouncementCard extends ConsumerWidget {
  const AnnouncementCard({super.key});

  Future<void> _openLink(BuildContext context, Uri link) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final opened = await launchUrl(
        link,
        mode: LaunchMode.externalApplication,
      );
      if (!opened) messenger.showError("Couldn't open the link");
    } catch (e) {
      debugPrint('launchUrl failed: $e');
      messenger.showError("Couldn't open the link");
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Announcement? announcement = ref
        .watch(announcementProvider)
        .valueOrNull;
    final dismissed = ref.watch(dismissedAnnouncementProvider);
    if (announcement == null || announcement.text == dismissed) {
      return const SizedBox.shrink();
    }

    final textTheme = Theme.of(context).textTheme;
    final link = announcement.link;

    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
        decoration: BoxDecoration(
          color: AppColors.background,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 2),
              child: Icon(
                Icons.campaign_rounded,
                size: 22,
                color: AppColors.primary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Padding(
                // Lines the first line up with the close button's centre
                padding: const EdgeInsets.only(top: 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      announcement.text,
                      style: textTheme.bodyMedium?.copyWith(
                        color: AppColors.text,
                        height: 1.45,
                      ),
                    ),
                    if (link != null)
                      TextButton(
                        onPressed: () => _openLink(context, link),
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(0, 36),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text('Open link'),
                      ),
                  ],
                ),
              ),
            ),
            IconButton(
              tooltip: 'Close',
              visualDensity: VisualDensity.compact,
              onPressed: () =>
                  ref.read(dismissedAnnouncementProvider.notifier).state =
                      announcement.text,
              icon: const Icon(
                Icons.close_rounded,
                size: 20,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
