import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shelf_snap/features/auth/providers/auth_provider.dart';
import 'package:shelf_snap/features/library/repositories/library_repository.dart';
import 'package:shelf_snap/features/library/models/library_model.dart';
import 'package:shelf_snap/features/library/models/book_model.dart';
import 'package:shelf_snap/features/library/models/join_request.dart';
import 'package:shelf_snap/features/library/services/genre_tagging_service.dart';
import 'package:shelf_snap/features/profile/models/user_model.dart';
import 'package:shelf_snap/features/profile/providers/user_provider.dart';

final genreTaggingServiceProvider = Provider((ref) => GenreTaggingService());

final libraryRepositoryProvider = Provider(
  (ref) =>
      LibraryRepository(genreTagger: ref.read(genreTaggingServiceProvider)),
);

// Library picked most recently in a save sheet; resets when the user changes
final lastLibraryIdProvider = StateProvider<String?>((ref) {
  ref.watch(currentUidProvider);
  return null;
});

// Which of the given reading keys a library already has, for marking
// duplicates before a save. Keys come comma-joined and sorted, since a List
// isn't a stable family key. One read per 30 books (Firestore's whereIn cap).
final ownedKeysProvider = FutureProvider.autoDispose
    .family<Set<String>, ({String libraryId, String keys})>((ref, args) async {
      if (args.keys.isEmpty) return {};
      final keys = args.keys.split(',');
      final repo = ref.watch(libraryRepositoryProvider);
      return {
        for (var i = 0; i < keys.length; i += 30)
          ...await repo.ownedKeys(
            args.libraryId,
            keys.sublist(i, min(i + 30, keys.length)),
          ),
      };
    });

// Books loaded per page in the library detail grid
const booksPageSize = 30;

// How many books the detail grid has asked for so far
final booksLimitProvider = StateProvider.autoDispose.family<int, String>(
  (ref, libraryId) => booksPageSize,
);

// All libraries for a user
final userLibrariesProvider = StreamProvider.family<List<LibraryModel>, String>(
  (ref, userId) =>
      ref.watch(libraryRepositoryProvider).watchUserLibraries(userId),
);

// Public libraries anyone can find, newest activity first, up to 20
final publicLibrariesProvider = StreamProvider.autoDispose<List<LibraryModel>>(
  (ref) => ref.watch(libraryRepositoryProvider).watchPublicLibraries(),
);

// Libraries the user can add books to: ones they own or edit.
// Viewers can't save books there, so pickers don't list them.
final editableLibrariesProvider =
    Provider.family<AsyncValue<List<LibraryModel>>, String>((ref, userId) {
      return ref
          .watch(userLibrariesProvider(userId))
          .whenData(
            (libraries) => libraries
                .where((l) => l.id != null && l.canEdit(userId))
                .toList(),
          );
    });

// True when the signed-in user edits this library; null while it loads.
// select() so a count change on the library doesn't restart book queries.
final canEditLibraryProvider = Provider.autoDispose.family<bool?, String>((
  ref,
  libraryId,
) {
  final uid = ref.watch(currentUidProvider).valueOrNull;
  return ref.watch(
    libraryProvider(libraryId).select((a) => a.valueOrNull?.canEdit(uid)),
  );
});

// Newest books in a library, up to the current limit. Viewers only get
// public books, so this waits until it knows who is looking.
final libraryBooksProvider = StreamProvider.autoDispose
    .family<List<BookModel>, String>((ref, libraryId) {
      final limit = ref.watch(booksLimitProvider(libraryId));
      final canEdit = ref.watch(canEditLibraryProvider(libraryId));
      if (canEdit == null) return const Stream.empty();

      return ref
          .watch(libraryRepositoryProvider)
          .watchBooks(libraryId, limit: limit, publicOnly: !canEdit);
    });

// How many sold books the Sold list has asked for so far
final soldLimitProvider = StateProvider.autoDispose.family<int, String>(
  (ref, libraryId) => booksPageSize,
);

// Books sold out of a library, latest sale first. Editors only, so this
// waits for the role and gives others an empty list without a query.
final soldBooksProvider = StreamProvider.autoDispose
    .family<List<BookModel>, String>((ref, libraryId) {
      final limit = ref.watch(soldLimitProvider(libraryId));
      final canEdit = ref.watch(canEditLibraryProvider(libraryId));
      if (canEdit == null) return const Stream.empty();
      if (!canEdit) return Stream.value(const []);

      return ref
          .watch(libraryRepositoryProvider)
          .watchSoldBooks(libraryId, limit: limit);
    });

final libraryProvider = StreamProvider.autoDispose
    .family<LibraryModel?, String>(
      (ref, libraryId) =>
          ref.watch(libraryRepositoryProvider).watchLibrary(libraryId),
    );

// One saved book, live, so edits show on the book page
final libraryBookProvider = StreamProvider.autoDispose
    .family<BookModel?, ({String libraryId, String bookId})>(
      (ref, ids) => ref
          .watch(libraryRepositoryProvider)
          .watchBook(ids.libraryId, ids.bookId),
    );

// Every edition of one book on the shelf of a library the user owns or
// edits, private ones included. Sold records are left out, so Add another
// copy never lands on one.
final ownedEditionsProvider = StreamProvider.autoDispose
    .family<List<BookModel>, ({String libraryId, String readingKey})>(
      (ref, args) => ref
          .watch(libraryRepositoryProvider)
          .watchEditions(args.libraryId, args.readingKey, publicOnly: false),
    );

// Keys from one chunk of search results that the libraries the user owns
// or edits hold. Keyed by the joined keys, since lists don't compare by value.
final ownedReadingKeysProvider = FutureProvider.autoDispose
    .family<Set<String>, String>((ref, joinedKeys) async {
      final uid = ref.watch(currentUidProvider).valueOrNull;
      if (uid == null || joinedKeys.isEmpty) return {};

      // select() so a bookCount change doesn't run the queries again
      final ownedIds = ref.watch(
        userLibrariesProvider(uid).select(
          (a) => (a.valueOrNull ?? const <LibraryModel>[])
              .where((l) => l.canEdit(uid) && l.id != null)
              .map((l) => l.id!)
              .join('|'),
        ),
      );
      if (ownedIds.isEmpty) return {};

      final repo = ref.watch(libraryRepositoryProvider);
      final keys = joinedKeys.split('|');
      final sets = await Future.wait([
        for (final id in ownedIds.split('|')) repo.ownedKeys(id, keys),
      ]);
      return {for (final s in sets) ...s};
    });

// Member profiles of a library, owner first, then by name
final libraryMembersProvider = StreamProvider.autoDispose
    .family<List<UserModel>, String>((ref, libraryId) {
      final library = ref.watch(libraryProvider(libraryId)).valueOrNull;
      if (library == null) return const Stream.empty();

      return ref
          .watch(userRepositoryProvider)
          .watchUsers(library.members)
          .map(
            (users) => [...users]
              ..sort((a, b) {
                if (a.uid == library.ownerId) return -1;
                if (b.uid == library.ownerId) return 1;
                return a.name.toLowerCase().compareTo(b.name.toLowerCase());
              }),
          );
    });

// True while the signed-in user has asked to join this library
final hasRequestedToJoinProvider = StreamProvider.autoDispose
    .family<bool, String>((ref, libraryId) {
      final uid = ref.watch(currentUidProvider).valueOrNull;
      if (uid == null) return Stream.value(false);

      return ref
          .watch(libraryRepositoryProvider)
          .watchHasRequested(libraryId, uid);
    });

// Requests waiting on one library. Only the owner can read them, so
// everyone else gets an empty list without a query.
final joinRequestsProvider = StreamProvider.autoDispose
    .family<List<JoinRequest>, String>((ref, libraryId) {
      final uid = ref.watch(currentUidProvider).valueOrNull;
      final ownerId = ref.watch(
        libraryProvider(libraryId).select((a) => a.valueOrNull?.ownerId),
      );
      if (uid == null || ownerId != uid) return Stream.value(const []);

      return ref.watch(libraryRepositoryProvider).watchJoinRequests(libraryId);
    });

// Requests waiting on every library the signed-in user owns, for
// Notifications and the bell's badge
final ownerJoinRequestsProvider = StreamProvider.autoDispose<List<JoinRequest>>(
  (ref) {
    final uid = ref.watch(currentUidProvider).valueOrNull;
    if (uid == null) return Stream.value(const []);

    return ref.watch(libraryRepositoryProvider).watchOwnerJoinRequests(uid);
  },
);

// Books in one library matching every word of [query]; for search boxes
// that keep their own text, like the lend sheet
final bookQuerySearchProvider = StreamProvider.autoDispose
    .family<List<BookModel>, ({String libraryId, String query})>((ref, args) {
      final words = BookModel.sanitizeWords(args.query);
      if (words.isEmpty) return Stream.value(const []);

      // The longest word narrows the query the most
      words.sort((a, b) => b.length.compareTo(a.length));

      final canEdit = ref.watch(canEditLibraryProvider(args.libraryId));
      if (canEdit == null) return const Stream.empty();

      return ref
          .watch(libraryRepositoryProvider)
          .searchBooks(
            args.libraryId,
            words.first,
            publicOnly: !canEdit,
            limit: 20,
          )
          .map(
            (books) => books.where((book) {
              final tokens = book.searchTokens.toSet();
              return words.every(tokens.contains);
            }).toList(),
          );
    });

// Text typed in a library's search box
final bookSearchQueryProvider = StateProvider.autoDispose
    .family<String, String>((ref, libraryId) => '');

// Books matching every word of the search; empty when the box is empty
final libraryBookSearchProvider = StreamProvider.autoDispose
    .family<List<BookModel>, String>((ref, libraryId) {
      final words = BookModel.sanitizeWords(
        ref.watch(bookSearchQueryProvider(libraryId)),
      );
      if (words.isEmpty) return Stream.value(const []);

      words.sort((a, b) => b.length.compareTo(a.length));

      final canEdit = ref.watch(canEditLibraryProvider(libraryId));
      if (canEdit == null) return const Stream.empty();

      return ref
          .watch(libraryRepositoryProvider)
          .searchBooks(libraryId, words.first, publicOnly: !canEdit)
          .map(
            (books) => books.where((book) {
              final tokens = book.searchTokens.toSet();
              return words.every(tokens.contains);
            }).toList(),
          );
    });
