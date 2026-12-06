import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shelf_snap/features/announcement/models/announcement.dart';
import 'package:shelf_snap/features/announcement/repositories/announcement_repository.dart';
import 'package:shelf_snap/features/auth/providers/auth_provider.dart';

final announcementRepositoryProvider = Provider(
  (ref) => AnnouncementRepository(),
);

// Not autoDispose: one listener for the whole session, so switching tabs
// doesn't read the document again. Rules only let signed-in users read it.
final announcementProvider = StreamProvider<Announcement?>((ref) {
  final uid = ref.watch(currentUidProvider).valueOrNull;
  if (uid == null) return Stream.value(null);

  return ref.watch(announcementRepositoryProvider).watchAnnouncement();
});

// The text of the announcement closed this session. A new message from the
// admin panel has different text, so it shows again.
final dismissedAnnouncementProvider = StateProvider<String?>((ref) => null);
