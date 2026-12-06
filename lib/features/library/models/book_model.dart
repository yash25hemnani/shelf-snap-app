import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diacritic/diacritic.dart';
import 'package:shelf_snap/core/utils/date_format.dart';
import 'package:shelf_snap/core/utils/rupees.dart';
import 'package:shelf_snap/features/library/models/genre.dart';

/// Which provider the book details came from; manual = typed in by hand.
enum BookSource { google, openlibrary, manual }

/// Who can see a book in a library. Private books are only for editors.
/// Sold books are too: a selling library's last copy has gone, and the
/// book stays only as a record of the sale. Public queries filter on
/// public, so a sold book leaves every public view on its own.
enum BookVisibility { public, private, sold }

/// One edition of a book. Mirrors the backend's `BookDetails`, plus the
/// fields that only exist once the book is saved (id, libraryId, addedAt,
/// noOfCopies).
class BookModel {
  // Null until the book is saved.
  final String? id;
  final String? libraryId; // from the doc path when loaded, never stored
  final DateTime? addedAt;
  final int noOfCopies; // physical copies of this edition
  final int lentCount; // copies out on loan; only LoanRepository writes it

  // Provider ids, kept as matching hints.
  final String? googleBooksId;
  final String? workId; // Open Library work, without the "/works/" prefix
  final String? isbn; // always ISBN-13

  // The book.
  final String title;
  final String? subtitle;
  final List<String> authors;
  final String? description;
  final List<String> categories;
  // From our fixed list, set by the API after the book is saved; empty until
  // then, or when the model didn't know the book
  final List<Genre> genres;

  // The edition.
  final String? publisher;
  final String? publishedDate; // "2001", "2001-09" or "2001-09-14"
  final int? pageCount;
  final String? language; // ISO 639-1
  final String? coverUrl;

  final BookSource? source;
  final String? acquisition; // "Bought at Crossword", null = not set
  final String? originalLanguage; // Set by the user, null = not set
  final BookVisibility visibility;

  // Selling, in whole rupees. price is the asking price, shown on the
  // public page; soldPrice and soldAt record the latest copy sold.
  final int? price;
  final int? soldPrice;
  final DateTime? soldAt;

  /// Placeholder when the provider sends no title.
  static const unknownTitle = 'Unknown Title';

  /// Search tokens are word prefixes between these lengths.
  static const searchTokenMin = 2;
  static const searchTokenMax = 15;

  const BookModel({
    this.id,
    this.libraryId,
    this.addedAt,
    this.noOfCopies = 1,
    this.lentCount = 0,
    this.googleBooksId,
    this.workId,
    this.isbn,
    required this.title,
    this.subtitle,
    this.authors = const [],
    this.description,
    this.categories = const [],
    this.genres = const [],
    this.publisher,
    this.publishedDate,
    this.pageCount,
    this.language,
    this.coverUrl,
    this.source,
    this.acquisition,
    this.originalLanguage,
    this.visibility = BookVisibility.public,
    this.price,
    this.soldPrice,
    this.soldAt,
  });

  /// One book from /search-books, /isbn-search or /identify-books.
  factory BookModel.fromApi(Map<String, dynamic> json) => BookModel(
    googleBooksId: json['googleBooksId'] as String?,
    workId: json['workId'] as String?,
    isbn: json['isbn'] as String?,
    title: json['title'] as String? ?? unknownTitle,
    subtitle: json['subtitle'] as String?,
    authors: (json['authors'] as List?)?.cast<String>() ?? const [],
    description: json['description'] as String?,
    categories: (json['categories'] as List?)?.cast<String>() ?? const [],
    genres: Genre.listFrom(json['genres']),
    publisher: json['publisher'] as String?,
    publishedDate: json['publishedDate'] as String?,
    pageCount: (json['pageCount'] as num?)?.toInt(),
    language: json['language'] as String?,
    coverUrl: json['coverUrl'] as String?,
    source: BookSource.values.asNameMap()[json['source']],
  );

  /// A saved doc is the API shape plus our own fields.
  factory BookModel.fromMap(String id, Map<String, dynamic> map) =>
      BookModel.fromApi(map).copyWith(
        id: id,
        addedAt: (map['addedAt'] as Timestamp?)?.toDate(),
        noOfCopies: (map['noOfCopies'] as num?)?.toInt(),
        lentCount: (map['lentCount'] as num?)?.toInt(),
        acquisition: map['acquisition'] as String?,
        originalLanguage: map['originalLanguage'] as String?,
        // Books saved before visibility existed are public
        visibility:
            BookVisibility.values.asNameMap()[map['visibility']] ??
            BookVisibility.public,
        price: (map['price'] as num?)?.toInt(),
        soldPrice: (map['soldPrice'] as num?)?.toInt(),
        soldAt: (map['soldAt'] as Timestamp?)?.toDate(),
      );

  Map<String, dynamic> toMap() => {
    'addedAt': Timestamp.fromDate(addedAt ?? DateTime.now()),
    'noOfCopies': noOfCopies,
    'googleBooksId': googleBooksId,
    'workId': workId,
    'isbn': isbn,
    'title': title,
    'subtitle': subtitle,
    'authors': authors,
    'description': description,
    'categories': categories,
    'genres': genres.map((g) => g.name).toList(),
    'publisher': publisher,
    'publishedDate': publishedDate,
    'pageCount': pageCount,
    'language': language,
    'coverUrl': coverUrl,
    'source': source?.name,
    'acquisition': acquisition,
    'originalLanguage': originalLanguage,
    'visibility': visibility.name,
    'price': price,
    'soldPrice': soldPrice,
    'soldAt': soldAt == null ? null : Timestamp.fromDate(soldAt!),
    'searchTokens': searchTokens,
    // Same book in any edition; lets the search page find it in libraries
    'readingKey': readingKey,
  };

  /// Only our own fields change; the book facts come from the provider.
  BookModel copyWith({
    String? id,
    String? libraryId,
    DateTime? addedAt,
    int? noOfCopies,
    int? lentCount,
    List<Genre>? genres,
    String? acquisition,
    String? originalLanguage,
    BookVisibility? visibility,
    int? price,
    int? soldPrice,
    DateTime? soldAt,
  }) => BookModel(
    id: id ?? this.id,
    libraryId: libraryId ?? this.libraryId,
    addedAt: addedAt ?? this.addedAt,
    noOfCopies: noOfCopies ?? this.noOfCopies,
    lentCount: lentCount ?? this.lentCount,
    googleBooksId: googleBooksId,
    workId: workId,
    isbn: isbn,
    title: title,
    subtitle: subtitle,
    authors: authors,
    description: description,
    categories: categories,
    genres: genres ?? this.genres,
    publisher: publisher,
    publishedDate: publishedDate,
    pageCount: pageCount,
    language: language,
    coverUrl: coverUrl,
    source: source,
    acquisition: acquisition ?? this.acquisition,
    originalLanguage: originalLanguage ?? this.originalLanguage,
    visibility: visibility ?? this.visibility,
    price: price ?? this.price,
    soldPrice: soldPrice ?? this.soldPrice,
    soldAt: soldAt ?? this.soldAt,
  );

  bool get isPrivate => visibility == BookVisibility.private;

  bool get isSold => visibility == BookVisibility.sold;

  /// Copies on the shelf right now.
  int get availableCopies => noOfCopies - lentCount;

  /// "₹350, 6 Dec" for the last sale, either part alone when the other is
  /// missing; null when there's neither.
  String? get soldLine {
    final parts = [
      if (soldPrice case final price?) rupees(price),
      if (soldAt case final at?) dayMonth(at),
    ];
    return parts.isEmpty ? null : parts.join(', ');
  }

  /// "A, B" for display; null when there are no authors.
  String? get authorLine => authors.isEmpty ? null : authors.join(', ');

  /// Word prefixes of the title, subtitle and authors.
  /// "Harry Potter" → ha, har, harr, harry, po, pot, ...
  List<String> get searchTokens {
    final text = [
      if (title != unknownTitle) title,
      ?subtitle,
      ...authors,
    ].join(' ');

    final tokens = <String>{};
    for (final word in sanitizeWords(text)) {
      for (var i = searchTokenMin; i <= word.length; i++) {
        tokens.add(word.substring(0, i));
      }
    }
    return tokens.toList();
  }

  /// Lowercase, accent-free words for search, cut to the token length limits.
  static List<String> sanitizeWords(String s) =>
      removeDiacritics(s.toLowerCase())
          .split(RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true))
          .where((w) => w.length >= searchTokenMin)
          .map(
            (w) =>
                w.length > searchTokenMax ? w.substring(0, searchTokenMax) : w,
          )
          .toList();

  @override
  String toString() =>
      'BookModel(id: $id, title: "$title", authors: $authors, isbn: $isbn)';

  static String normalize(String s) {
    var out = removeDiacritics(s.toLowerCase()); // "Misérables" → "miserables"

    out = out.replaceAll(RegExp(r'\(.*?\)|（.*?）'), ''); // drop "(Book 1)"

    out = out.trim().replaceFirst(
      RegExp(r'^(the|a|an)\s+'),
      '',
    ); // drop a leading article

    return out.replaceAll(
      RegExp(r'[^\p{L}\p{M}\p{N}]', unicode: true),
      '',
    ); // letters, marks, digits only
  }

  String? get readingKey {
    if (title == unknownTitle || authors.isEmpty) return null;

    final titlePart = normalize(title);
    final authorPart = normalize(authors.first);
    if (titlePart.isEmpty || authorPart.isEmpty) return null;

    return '${titlePart}_$authorPart';
  }
}
