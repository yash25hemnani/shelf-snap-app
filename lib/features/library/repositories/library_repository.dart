import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:shelf_snap/features/library/models/book_model.dart';
import 'package:shelf_snap/features/library/models/join_request.dart';
import 'package:shelf_snap/features/library/models/library_model.dart';
import 'package:shelf_snap/features/library/models/library_report.dart';
import 'package:shelf_snap/features/library/services/genre_tagging_service.dart';

class LibraryRepository {
  LibraryRepository({GenreTaggingService? genreTagger})
    : _genreTagger = genreTagger ?? GenreTaggingService();

  final _db = FirebaseFirestore.instance;
  final GenreTaggingService _genreTagger;

  // Create a library, returning its generated id
  DocumentReference<Map<String, dynamic>> _handleDoc(String handle) =>
      _db.collection('libraryHandles').doc(handle);

  // Writes genres onto books addBooks just saved. Runs after the save, not
  // awaited, so adding stays fast; if it fails the books just stay untagged
  // until the backfill.
  Future<void> _tagGenres(
    List<(DocumentReference<Map<String, dynamic>>, BookModel)> added,
  ) async {
    if (added.isEmpty) return;
    try {
      final genres = await _genreTagger.tagGenres([
        for (final (_, book) in added) book,
      ]);

      final batch = _db.batch();
      var writes = 0;
      for (var i = 0; i < added.length; i++) {
        if (genres[i].isEmpty) continue;
        batch.update(added[i].$1, {
          'genres': genres[i].map((g) => g.name).toList(),
        });
        writes++;
      }
      if (writes > 0) await batch.commit();
    } catch (e) {
      debugPrint('Genre tagging failed: $e');
    }
  }

  // Creates the library, and reserves its handle in the same batch so two
  // libraries can't end up with one web address
  Future<String> createLibrary(LibraryModel library) async {
    final data = library.toMap();
    // Ensure owner in members
    data["members"] = {...library.members, library.ownerId}.toList();
    data["editors"] = {library.ownerId}.toList();

    final ref = _db.collection("libraries").doc();
    final batch = _db.batch()..set(ref, data);
    if (library.handle != null) {
      batch.set(_handleDoc(library.handle!), {
        'libraryId': ref.id,
        'ownerId': library.ownerId,
      });
    }
    await batch.commit();
    return ref.id;
  }

  // Only the fields the edit form changes, so counts and members are untouched.
  // A new handle swaps the reservation: old one freed, new one taken.
  Future<void> updateLibrary(LibraryModel library, {String? oldHandle}) {
    final batch = _db.batch()
      ..update(_db.collection('libraries').doc(library.id), {
        'name': library.name,
        'description': library.description,
        'location': library.location,
        'banner': library.banner,
        'access': library.access.name,
        'handle': library.handle,
        'selling': library.selling,
        'updatedAt': Timestamp.now(),
      });

    if (library.handle != oldHandle) {
      if (oldHandle != null) batch.delete(_handleDoc(oldHandle));
      if (library.handle != null) {
        batch.set(_handleDoc(library.handle!), {
          'libraryId': library.id,
          'ownerId': library.ownerId,
        });
      }
    }
    return batch.commit();
  }

  // True when another library already uses this handle
  Future<bool> isHandleTaken(String handle, {String? libraryId}) async {
    final snap = await _handleDoc(handle).get();
    return snap.exists && snap.data()?['libraryId'] != libraryId;
  }

  // The library a web address points at, for opening a link or QR code.
  // Null when the handle is free, or the library is private to this user
  // (the rules refuse the read).
  Future<LibraryModel?> findLibraryByHandle(String handle) async {
    final handleSnap = await _handleDoc(handle).get();
    final libraryId = handleSnap.data()?['libraryId'] as String?;
    if (libraryId == null) return null;

    try {
      final snap = await _db.collection('libraries').doc(libraryId).get();
      if (!snap.exists) return null;
      final library = LibraryModel.fromMap(snap.id, snap.data()!);
      // A private library keeps its handle; only open ones answer to it
      return library.handle == handle ? library : null;
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') return null;
      rethrow;
    }
  }

  // Sends a report on a public or unlisted library to be reviewed
  Future<void> reportLibrary(LibraryReport report) =>
      _db.collection('reports').doc(report.id).set(report.toMap());

  // Hands the library to another member. The old owner stays on as an
  // editor. The handle and waiting join requests carry the owner too, so
  // they move in the same batch; the rules check all three together.
  Future<void> transferOwnership(
    LibraryModel library,
    String newOwnerId,
  ) async {
    final libraryRef = _db.collection('libraries').doc(library.id);
    final requests = await _joinRequests(library.id!).limit(400).get();

    final batch = _db.batch()
      ..update(libraryRef, {
        'ownerId': newOwnerId,
        'editors': {...library.editors, library.ownerId, newOwnerId}.toList(),
        'updatedAt': Timestamp.now(),
      });
    if (library.handle != null) {
      batch.update(_handleDoc(library.handle!), {'ownerId': newOwnerId});
    }
    for (final doc in requests.docs) {
      batch.update(doc.reference, {'ownerId': newOwnerId});
    }
    await batch.commit();
  }

  // Most recently active public libraries. Capped, since anyone can list
  // them; the access filter is also what lets the rules allow the query.
  Stream<List<LibraryModel>> watchPublicLibraries({int limit = 20}) {
    return _db
        .collection('libraries')
        .where('access', isEqualTo: LibraryAccess.public.name)
        .orderBy('updatedAt', descending: true)
        .limit(limit)
        .snapshots()
        .map(
          (snapshot) => snapshot.docs
              .map((doc) => LibraryModel.fromMap(doc.id, doc.data()))
              .toList(),
        );
  }

  // Stream and watch all libraries for a user
  Stream<List<LibraryModel>> watchUserLibraries(String userId) {
    return _db
        .collection("libraries")
        .where("members", arrayContains: userId)
        .snapshots()
        .map(
          (snapshot) => snapshot.docs
              .map((doc) => LibraryModel.fromMap(doc.id, doc.data()))
              .toList(),
        );
  }

  Stream<LibraryModel?> watchLibrary(String libraryId) {
    return _db.collection('libraries').doc(libraryId).snapshots().map((snap) {
      // Null once the library is deleted
      if (!snap.exists) return null;

      return LibraryModel.fromMap(libraryId, snap.data()!);
    });
  }

  // Find the doc for the same book, in any edition, in a library, or null if
  // there isn't one. Books with no reading key (unknown title or no author)
  // fall back to the ISBN, then to the exact title, since a book typed in
  // without an author has nothing else to match on. Sold records don't
  // count: a sold book bought again starts a new doc, and the sale stays in
  // the Sold list.
  Future<DocumentReference<Map<String, dynamic>>?> findBookInLibrary(
    String libraryId,
    BookModel book,
  ) async {
    final readingKey = book.readingKey;
    final isbn = book.isbn;
    final hasTitle =
        book.title.isNotEmpty && book.title != BookModel.unknownTitle;
    if (readingKey == null && isbn == null && !hasTitle) return null;

    final books = _db
        .collection('libraries')
        .doc(libraryId)
        .collection('books');
    final query = readingKey != null
        ? books.where('readingKey', isEqualTo: readingKey)
        : isbn != null
        ? books.where('isbn', isEqualTo: isbn)
        : books.where('title', isEqualTo: book.title);
    // A few, since sold records of the same book can come first
    final matches = await query.limit(10).get();

    for (final doc in matches.docs) {
      if (doc.data()['visibility'] != BookVisibility.sold.name) {
        return doc.reference;
      }
    }
    return null;
  }

  // Adds books to a library. A book already there, or repeated in this list,
  // becomes one more copy. Returns how many were new and how many were copies.
  // New books without genres get them from the API once the save is done.
  Future<({int added, int copies})> addBooks(
    String libraryId,
    List<BookModel> books,
  ) async {
    final libraryRef = _db.collection('libraries').doc(libraryId);
    final batch = _db.batch();
    final now = DateTime.now();

    // Books created earlier in this call, by the same key findBookInLibrary
    // matches on, since the database doesn't have them yet
    final created = <String, DocumentReference<Map<String, dynamic>>>{};
    final untagged = <(DocumentReference<Map<String, dynamic>>, BookModel)>[];
    var added = 0;
    var copies = 0;

    for (final book in books) {
      final key = book.readingKey ?? book.isbn;
      final existingRef =
          (key == null ? null : created[key]) ??
          await findBookInLibrary(libraryId, book);

      if (existingRef != null) {
        batch.update(existingRef, {'noOfCopies': FieldValue.increment(1)});
        copies++;
        continue;
      }

      final bookRef = libraryRef.collection('books').doc();
      batch.set(bookRef, book.copyWith(addedAt: now).toMap());
      if (key != null) created[key] = bookRef;
      // Books from Discover already have genres; an unknown title has
      // nothing for the model to go on
      if (book.genres.isEmpty && book.title != BookModel.unknownTitle) {
        untagged.add((bookRef, book));
      }
      added++;
    }

    // Every book is one more physical copy; only new docs are new editions
    batch.update(libraryRef, {
      'bookCount': FieldValue.increment(books.length),
      'uniqueCount': FieldValue.increment(added),
      'updatedAt': Timestamp.now(),
    });

    await batch.commit();
    unawaited(_tagGenres(untagged));
    return (added: added, copies: copies);
  }

  // One more copy of a book already in the library. Goes by doc id, so it
  // also works for editions without an ISBN.
  Future<void> addCopy(String libraryId, String bookId) {
    final libraryRef = _db.collection('libraries').doc(libraryId);
    final batch = _db.batch()
      ..update(libraryRef.collection('books').doc(bookId), {
        'noOfCopies': FieldValue.increment(1),
      })
      ..update(libraryRef, {
        'bookCount': FieldValue.increment(1),
        'updatedAt': Timestamp.now(),
      });
    return batch.commit();
  }

  // One copy fewer, keeping the book. The page stops at one copy and at the
  // copies out on loan; the rules refuse fewer copies than are lent.
  Future<void> removeCopy(String libraryId, String bookId) {
    final libraryRef = _db.collection('libraries').doc(libraryId);
    final batch = _db.batch()
      ..update(libraryRef.collection('books').doc(bookId), {
        'noOfCopies': FieldValue.increment(-1),
      })
      ..update(libraryRef, {
        'bookCount': FieldValue.increment(-1),
        'updatedAt': Timestamp.now(),
      });
    return batch.commit();
  }

  // Sells one copy from the shelf; copies out on loan can't be sold. The
  // last copy keeps the doc as a 'sold' record with no copies, so it drops
  // out of the counts and every public view.
  Future<void> sellCopy(
    String libraryId,
    BookModel book, {
    int? soldPrice,
  }) async {
    if (book.availableCopies < 1) {
      throw Exception('Every copy is out on loan');
    }
    final libraryRef = _db.collection('libraries').doc(libraryId);
    final last = book.noOfCopies == 1;
    final now = Timestamp.now();
    final batch = _db.batch()
      ..update(libraryRef.collection('books').doc(book.id), {
        'noOfCopies': last ? 0 : FieldValue.increment(-1),
        if (last) 'visibility': BookVisibility.sold.name,
        'soldPrice': soldPrice,
        'soldAt': now,
      })
      ..update(libraryRef, {
        'bookCount': FieldValue.increment(-1),
        if (last) 'uniqueCount': FieldValue.increment(-1),
        'soldCount': FieldValue.increment(1),
        'soldTotal': FieldValue.increment(soldPrice ?? 0),
        'updatedAt': now,
      });
    await batch.commit();
  }

  // Takes back one sale: the copy returns to the shelf and the library's
  // totals drop by it. [soldOut] says the sale took the last copy. The
  // snackbar's Undo passes what the book was before; a sold book put back
  // later goes public with no sale on it.
  Future<void> undoSale(
    String libraryId,
    String bookId, {
    required int? soldPrice,
    required bool soldOut,
    BookVisibility visibility = BookVisibility.public,
    int? previousSoldPrice,
    DateTime? previousSoldAt,
  }) {
    final libraryRef = _db.collection('libraries').doc(libraryId);
    final batch = _db.batch()
      ..update(libraryRef.collection('books').doc(bookId), {
        'noOfCopies': FieldValue.increment(1),
        'visibility': visibility.name,
        'soldPrice': previousSoldPrice,
        'soldAt': previousSoldAt == null
            ? null
            : Timestamp.fromDate(previousSoldAt),
      })
      ..update(libraryRef, {
        'bookCount': FieldValue.increment(1),
        if (soldOut) 'uniqueCount': FieldValue.increment(1),
        'soldCount': FieldValue.increment(-1),
        'soldTotal': FieldValue.increment(-(soldPrice ?? 0)),
        'updatedAt': Timestamp.now(),
      });
    return batch.commit();
  }

  // Which of [keys] this library has on the shelf, in any edition. At most
  // 30 keys, Firestore's limit for whereIn. Sold records are dropped here,
  // not in the query, since a second whereIn would go past that limit.
  Future<Set<String>> ownedKeys(String libraryId, List<String> keys) async {
    if (keys.isEmpty) return {};
    final snap = await _db
        .collection('libraries')
        .doc(libraryId)
        .collection('books')
        .where('readingKey', whereIn: keys)
        .get();
    return {
      for (final d in snap.docs)
        if (d.data()['visibility'] != BookVisibility.sold.name)
          d.data()['readingKey'] as String,
    };
  }

  // What to tell the user after a save, e.g. "Saved 3 books, 1 as an
  // extra copy" or "Already in this library, added another copy"
  static String savedMessage(({int added, int copies}) result) {
    final (:added, :copies) = result;
    String books(int n) => n == 1 ? '1 book' : '$n books';

    if (copies == 0) return 'Saved ${books(added)}';
    if (added == 0) {
      return copies == 1
          ? 'Already in this library, added another copy'
          : 'Already in this library, added ${books(copies)} as extra copies';
    }
    final extra = copies == 1
        ? '1 as an extra copy'
        : '$copies as extra copies';
    return 'Saved ${books(added + copies)}, $extra';
  }

  // The library's books on the shelf: only public ones for viewers, public
  // and private for editors. The rules turn away a viewer's query that
  // could return a private book, so that filter is needed, not just tidy.
  // Sold books are left out for everyone; they have their own list.
  Query<Map<String, dynamic>> _books(String libraryId, bool publicOnly) {
    final books = _db
        .collection('libraries')
        .doc(libraryId)
        .collection('books');
    return publicOnly
        ? books.where('visibility', isEqualTo: BookVisibility.public.name)
        : books.where(
            'visibility',
            whereIn: [BookVisibility.public.name, BookVisibility.private.name],
          );
  }

  // Books whose last copy was sold, most recent sale first. Editors only;
  // the rules keep sold books from viewers.
  Stream<List<BookModel>> watchSoldBooks(
    String libraryId, {
    required int limit,
  }) {
    return _db
        .collection('libraries')
        .doc(libraryId)
        .collection('books')
        .where('visibility', isEqualTo: BookVisibility.sold.name)
        .orderBy('soldAt', descending: true)
        .limit(limit)
        .snapshots()
        .map(
          (s) => s.docs
              .map(
                (d) => BookModel.fromMap(
                  d.id,
                  d.data(),
                ).copyWith(libraryId: libraryId),
              )
              .toList(),
        );
  }

  // Watch books in a library. Each book remembers this library, so it can
  // be found again by its full path (libraries/{libraryId}/books/{id}).
  Stream<List<BookModel>> watchBooks(
    String libraryId, {
    required int limit,
    required bool publicOnly,
  }) {
    return _books(libraryId, publicOnly)
        .orderBy('addedAt', descending: true)
        .limit(limit)
        .snapshots()
        .map(
          (snapshot) => snapshot.docs
              .map(
                (doc) => BookModel.fromMap(
                  doc.id,
                  doc.data(),
                ).copyWith(libraryId: libraryId),
              )
              .toList(),
        );
  }

  // Newest books whose title, subtitle or author has a word starting with token
  Stream<List<BookModel>> searchBooks(
    String libraryId,
    String token, {
    required bool publicOnly,
    int limit = 50,
  }) {
    return _books(libraryId, publicOnly)
        .where('searchTokens', arrayContains: token)
        .orderBy('addedAt', descending: true)
        .limit(limit)
        .snapshots()
        .map(
          (s) => s.docs
              .map(
                (d) => BookModel.fromMap(
                  d.id,
                  d.data(),
                ).copyWith(libraryId: libraryId),
              )
              .toList(),
        );
  }

  // Deletes every book in the library, then the library itself.
  // Books go first because their rules check the library's members.
  // [handle] is freed along with the library
  Future<void> deleteLibrary(String libraryId, {String? handle}) async {
    final libraryRef = _db.collection('libraries').doc(libraryId);

    // A batch holds at most 500 writes. Join requests go too, or they'd
    // stay in the owner's notifications after the library is gone.
    for (final sub in ['books', 'joinRequests']) {
      while (true) {
        final page = await libraryRef.collection(sub).limit(400).get();
        if (page.docs.isEmpty) break;

        final batch = _db.batch();
        for (final doc in page.docs) {
          batch.delete(doc.reference);
        }
        await batch.commit();
      }
    }

    final batch = _db.batch()..delete(libraryRef);
    if (handle != null) batch.delete(_handleDoc(handle));
    await batch.commit();
  }

  // Remove one copy of a book, deleting the doc when it was the last copy
  Future<void> deleteBook(String libraryId, String bookId) async {
    final libraryRef = _db.collection('libraries').doc(libraryId);
    final bookRef = libraryRef.collection('books').doc(bookId);

    final snap = await bookRef.get();

    if (!snap.exists) return;

    final copies = (snap.data()?['noOfCopies'] as num?)?.toInt() ?? 1;

    // A sold book already left the counts when its last copy went; the
    // library's sales totals keep it
    if (copies == 0) return bookRef.delete();

    final batch = _db.batch();

    if (copies > 1) {
      // If more than one book, just reduce counts
      batch.update(bookRef, {'noOfCopies': FieldValue.increment(-1)});
      batch.update(libraryRef, {'bookCount': FieldValue.increment(-1)});
    } else {
      // If a single book, delete it then update countsfinal
      batch.delete(bookRef);
      batch.update(libraryRef, {
        'bookCount': FieldValue.increment(-1),
        'uniqueCount': FieldValue.increment(-1),
      });
    }
    await batch.commit();
  }

  // Owner removing someone, or a member leaving with their own uid
  Future<void> removeMember(String libraryId, String uid) {
    return _db.collection('libraries').doc(libraryId).update({
      'members': FieldValue.arrayRemove([uid]),
      'editors': FieldValue.arrayRemove([uid]),
      'updatedAt': Timestamp.now(),
    });
  }

  CollectionReference<Map<String, dynamic>> _joinRequests(String libraryId) =>
      _db.collection('libraries').doc(libraryId).collection('joinRequests');

  // Asks the owner of a public library to let this user in. The doc id is
  // the uid, so asking twice can't make two requests.
  Future<void> requestToJoin(
    LibraryModel library,
    String uid,
    String username,
  ) {
    final request = JoinRequest(
      uid: uid,
      libraryId: library.id!,
      username: username,
      ownerId: library.ownerId,
      libraryName: library.name,
      createdAt: DateTime.now(),
    );
    return _joinRequests(library.id!).doc(uid).set({
      ...request.toMap(),
      // Must equal request.time in the rules
      'createdAt': FieldValue.serverTimestamp(),
    });
  }

  // The requester cancelling, or the owner declining
  Future<void> deleteJoinRequest(String libraryId, String uid) =>
      _joinRequests(libraryId).doc(uid).delete();

  // True while this user has a request waiting on the library
  Stream<bool> watchHasRequested(String libraryId, String uid) =>
      _joinRequests(libraryId).doc(uid).snapshots().map((snap) => snap.exists);

  // Requests waiting on one library, oldest first. Capped, since the owner
  // works through them and they don't pile up.
  Stream<List<JoinRequest>> watchJoinRequests(
    String libraryId, {
    int limit = 50,
  }) {
    return _joinRequests(libraryId)
        .orderBy('createdAt')
        .limit(limit)
        .snapshots()
        .map((snap) => snap.docs.map(JoinRequest.fromDoc).toList());
  }

  // Requests waiting on every library this user owns, oldest first. No
  // orderBy, so a single-field index is enough; sorted here instead.
  Stream<List<JoinRequest>> watchOwnerJoinRequests(
    String ownerId, {
    int limit = 50,
  }) {
    return _db
        .collectionGroup('joinRequests')
        .where('ownerId', isEqualTo: ownerId)
        .limit(limit)
        .snapshots()
        .map(
          (snap) =>
              snap.docs.map(JoinRequest.fromDoc).toList()
                ..sort((a, b) => a.createdAt.compareTo(b.createdAt)),
        );
  }

  // Adds the requester as a member and clears the request in one batch,
  // so nobody is left a member with a request still waiting
  Future<void> approveJoinRequest(String libraryId, String uid) {
    final batch = _db.batch()
      ..update(_db.collection('libraries').doc(libraryId), {
        'members': FieldValue.arrayUnion([uid]),
        'updatedAt': Timestamp.now(),
      })
      ..delete(_joinRequests(libraryId).doc(uid));
    return batch.commit();
  }

  //
  Future<void> setEditor(String libraryId, String uid, bool isEditor) {
    return _db.collection('libraries').doc(libraryId).update({
      'editors': isEditor
          ? FieldValue.arrayUnion([uid])
          : FieldValue.arrayRemove([uid]),

      'updatedAt': Timestamp.now(),
    });
  }

  // Saves how the copy was acquired; empty text clears it
  Future<void> updateAcquisition(
    String libraryId,
    String bookId,
    String? text,
  ) async {
    final cleaned = text?.trim();

    final libraryRef = _db.collection('libraries').doc(libraryId);
    final bookRef = libraryRef.collection('books').doc(bookId);

    await bookRef.update({
      'acquisition': cleaned == null || cleaned.isEmpty ? null : cleaned,
    });
  }

  // The asking price in whole rupees; null clears it
  Future<void> updatePrice(String libraryId, String bookId, int? price) {
    final bookRef = _db
        .collection('libraries')
        .doc(libraryId)
        .collection('books')
        .doc(bookId);

    return bookRef.update({'price': price});
  }

  Future<void> updateOriginalLanguage(
    String libraryId,
    String bookId,
    String? code,
  ) async {
    final bookRef = _db
        .collection('libraries')
        .doc(libraryId)
        .collection('books')
        .doc(bookId);

    await bookRef.update({'originalLanguage': code});
  }

  // Adding books merges copies by ISBN, so two books in one library can't
  // share one. Two results at most: one of them may be this same book.
  Future<void> updateIsbn(String libraryId, String bookId, String? isbn) async {
    final books = _db
        .collection('libraries')
        .doc(libraryId)
        .collection('books');

    if (isbn != null) {
      final same = await books.where('isbn', isEqualTo: isbn).limit(2).get();
      if (same.docs.any((d) => d.id != bookId)) {
        throw Exception('Another book in this library already has this ISBN');
      }
    }

    await books.doc(bookId).update({'isbn': isbn});
  }

  // Fixes what a scan got wrong. Search tokens and the reading key come
  // from these fields, so they're rewritten with them.
  Future<void> updateDetails(
    String libraryId,
    String bookId, {
    required String title,
    String? subtitle,
    required List<String> authors,
    String? coverUrl,
  }) {
    final edited = BookModel(
      title: title,
      subtitle: subtitle,
      authors: authors,
    );

    return _db
        .collection('libraries')
        .doc(libraryId)
        .collection('books')
        .doc(bookId)
        .update({
          'title': title,
          'subtitle': subtitle,
          'authors': authors,
          'coverUrl': coverUrl,
          'searchTokens': edited.searchTokens,
          'readingKey': edited.readingKey,
        });
  }

  // Shows or hides many books at once, from the books grid's selection
  Future<void> updateVisibilityMany(
    String libraryId,
    List<String> bookIds,
    BookVisibility visibility,
  ) async {
    final books = _db
        .collection('libraries')
        .doc(libraryId)
        .collection('books');

    // A batch holds at most 500 writes
    for (var i = 0; i < bookIds.length; i += 400) {
      final batch = _db.batch();
      for (final id in bookIds.skip(i).take(400)) {
        batch.update(books.doc(id), {'visibility': visibility.name});
      }
      await batch.commit();
    }
  }

  // Removes whole books, every copy, from the books grid's selection. Books
  // out on loan are left alone (an editor's delete would be refused) and
  // returned, so the caller can say so.
  Future<List<BookModel>> deleteBooks(
    String libraryId,
    List<BookModel> books,
  ) async {
    final libraryRef = _db.collection('libraries').doc(libraryId);
    final lent = books.where((b) => b.lentCount > 0).toList();
    final removable = books
        .where((b) => b.lentCount == 0 && b.id != null)
        .toList();

    for (var i = 0; i < removable.length; i += 400) {
      final chunk = removable.skip(i).take(400).toList();
      final batch = _db.batch();
      for (final book in chunk) {
        batch.delete(libraryRef.collection('books').doc(book.id));
      }
      batch.update(libraryRef, {
        'bookCount': FieldValue.increment(
          -chunk.fold(0, (total, b) => total + b.noOfCopies),
        ),
        // Sold books have no copies and already left uniqueCount
        'uniqueCount': FieldValue.increment(
          -chunk.where((b) => !b.isSold).length,
        ),
        'updatedAt': Timestamp.now(),
      });
      await batch.commit();
    }
    return lent;
  }

  // Private books are hidden from viewers; only editors can change this
  Future<void> updateVisibility(
    String libraryId,
    String bookId,
    BookVisibility visibility,
  ) {
    return _db
        .collection('libraries')
        .doc(libraryId)
        .collection('books')
        .doc(bookId)
        .update({'visibility': visibility.name});
  }

  // One book, live; null once it's deleted
  // Every edition of one book in a library, live. Capped because a shelf
  // rarely holds more than a couple of editions of the same book.
  Stream<List<BookModel>> watchEditions(
    String libraryId,
    String readingKey, {
    required bool publicOnly,
  }) {
    return _books(libraryId, publicOnly)
        .where('readingKey', isEqualTo: readingKey)
        .limit(10)
        .snapshots()
        .map(
          (s) => s.docs
              .map(
                (d) => BookModel.fromMap(
                  d.id,
                  d.data(),
                ).copyWith(libraryId: libraryId),
              )
              .toList(),
        );
  }

  // One saved book, live; null once it's deleted
  Stream<BookModel?> watchBook(String libraryId, String bookId) {
    final libraryRef = _db.collection('libraries').doc(libraryId);

    return libraryRef.collection('books').doc(bookId).snapshots().map((snap) {
      if (!snap.exists) return null;

      return BookModel.fromMap(
        snap.id,
        snap.data()!,
      ).copyWith(libraryId: libraryId);
    });
  }
}
