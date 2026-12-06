import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shelf_snap/features/announcement/models/announcement.dart';

class AnnouncementRepository {
  final _db = FirebaseFirestore.instance;

  // One document, read once and then only when the admin panel changes it
  Stream<Announcement?> watchAnnouncement() {
    return _db
        .collection('config')
        .doc('app')
        .snapshots()
        .map((snap) => Announcement.fromConfig(snap.data()));
  }
}
