import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diacritic/diacritic.dart';
import 'package:flutter/painting.dart';
import 'package:shelf_snap/core/theme/app_colors.dart';

// Public libraries are listed for everyone signed in; unlisted ones open
// only from their link or QR code. Outsiders see only public books in
// both. Not called visibility, books have that.
enum LibraryAccess { private, unlisted, public }

class LibraryModel {
  final String? id;
  final String name;
  final String? description;
  // Where the books are: a street address or a Google Maps link, as typed
  final String? location;
  final String? coverUrl;
  final String ownerId;
  final int bookCount; // physical books, sum of noOfCopies
  final int uniqueCount; // distinct editions, one per book doc
  final List<String> members;
  final List<String> editors; // can edit copies; always inside members
  final String banner; // key in AppColors.libraryBanners
  final LibraryAccess access;
  // Web address name, the {handle} in /lib/{handle}; reserved in libraryHandles
  final String? handle;
  // Set by an admin after a report: the library stays private until they
  // clear it. Read-only here; rules reject any change from the app.
  final bool adminLocked;
  // The owner sells books from this library: books get a price, and a sold
  // book leaves the public page. Turning it off keeps prices and sales.
  final bool selling;
  final int soldCount; // copies sold, all time
  final int soldTotal; // whole rupees, sum of the sold prices
  final DateTime createdAt;
  final DateTime updatedAt;

  LibraryModel({
    this.id,
    required this.name,
    this.description,
    this.location,
    this.coverUrl,
    required this.ownerId,
    this.bookCount = 0,
    this.uniqueCount = 0,
    this.members = const [],
    this.editors = const [],
    this.banner = AppColors.defaultBanner,
    this.access = LibraryAccess.private,
    this.handle,
    this.adminLocked = false,
    this.selling = false,
    this.soldCount = 0,
    this.soldTotal = 0,
    required this.createdAt,
    required this.updatedAt,
  });

  Map<String, dynamic> toMap() => {
    'name': name,
    'description': description,
    'location': location,
    'coverUrl': coverUrl,
    'ownerId': ownerId,
    'bookCount': bookCount,
    'uniqueCount': uniqueCount,
    'members': members,
    'editors': editors,
    'banner': banner,
    'access': access.name,
    'handle': handle,
    'selling': selling,
    'soldCount': soldCount,
    'soldTotal': soldTotal,
    'createdAt': Timestamp.fromDate(createdAt),
    'updatedAt': Timestamp.fromDate(updatedAt),
  };

  factory LibraryModel.fromMap(String id, Map<String, dynamic> map) {
    return LibraryModel(
      id: id,
      name: map['name'] ?? 'Untitled',
      description: map['description'],
      location: map['location'],
      coverUrl: map['coverUrl'],
      ownerId: map['ownerId'] ?? '',
      bookCount: (map['bookCount'] as num?)?.toInt() ?? 0,
      uniqueCount: (map['uniqueCount'] as num?)?.toInt() ?? 0,
      members: List<String>.from(map['members'] ?? []),
      // Libraries made before editors existed: only the owner can edit
      editors: List<String>.from(map['editors'] ?? [map['ownerId'] ?? '']),
      // Missing or removed banner names fall back to the default
      banner: AppColors.libraryBanners.containsKey(map['banner'])
          ? map['banner'] as String
          : AppColors.defaultBanner,
      // Libraries made before access existed stay private
      access:
          LibraryAccess.values.asNameMap()[map['access']] ??
          LibraryAccess.private,
      handle: map['handle'],
      adminLocked: map['adminLocked'] == true,
      selling: map['selling'] == true,
      soldCount: (map['soldCount'] as num?)?.toInt() ?? 0,
      soldTotal: (map['soldTotal'] as num?)?.toInt() ?? 0,
      createdAt: (map['createdAt'] as Timestamp).toDate(),
      updatedAt: (map['updatedAt'] as Timestamp).toDate(),
    );
  }

  bool get isPublic => access == LibraryAccess.public;

  // A typed link opens as it is; an address opens a Google Maps search.
  // Null when there's no location.
  Uri? get locationUri {
    final text = location?.trim() ?? '';
    if (text.isEmpty) return null;
    final link = Uri.tryParse(text);
    if (link != null && (link.scheme == 'https' || link.scheme == 'http')) {
      return link;
    }
    return Uri.https('www.google.com', '/maps/search/', {
      'api': '1',
      'query': text,
    });
  }

  // True when the location is a link, so the page shows "Open in Maps"
  // instead of an address it can't read
  bool get locationIsLink {
    final scheme = Uri.tryParse(location?.trim() ?? '')?.scheme;
    return scheme == 'https' || scheme == 'http';
  }

  // Public or unlisted: people outside can open it, ask to join, and see
  // its web page
  bool get isOpen => access != LibraryAccess.private;

  // Prices and selling controls show only while the library is open: a
  // private library has no public page to sell from
  bool get isSelling => selling && isOpen;

  // The Sold shelf shows while the library sells, and after that while it
  // still has sales on record
  bool get hasSoldShelf => isSelling || soldCount > 0;

  String get accessLabel => switch (access) {
    LibraryAccess.private => 'Private',
    LibraryAccess.unlisted => 'Unlisted',
    LibraryAccess.public => 'Public',
  };

  // Owner first, then editors; the people who run the library
  List<String> get runBy => {ownerId, ...editors}.toList();

  // Rules accept 3-30 lowercase letters, digits and inner hyphens
  static final handlePattern = RegExp(r'^[a-z0-9][a-z0-9-]{1,28}[a-z0-9]$');

  // Words kept for the web catalog's own pages
  static const reservedHandles = {
    'admin',
    'api',
    'app',
    'about',
    'help',
    'login',
    'privacy',
    'terms',
  };

  // Suggested handle from a library name: "Café Books!" -> "cafe-books"
  static String slugify(String name) {
    final slug = removeDiacritics(
      name.toLowerCase(),
    ).replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    final capped = slug.length > 30 ? slug.substring(0, 30) : slug;
    return capped.replaceAll(RegExp(r'-+$'), '');
  }

  // The handle in a library link: the web catalog address
  // ("…/lib/book-buddies") or the catalog's Join button
  // ("shelfsnap://lib/book-buddies"); null for anything else
  static String? parseHandle(String input) {
    final text = input.trim().toLowerCase();
    final marker = text.lastIndexOf('/lib/');
    if (marker == -1) return null;
    final handle = text.substring(marker + 5).split(RegExp(r'[/?#]')).first;
    return handlePattern.hasMatch(handle) ? handle : null;
  }

  ImageProvider get bannerImage =>
      AssetImage(AppColors.libraryBanners[banner]!);

  // True when this user can edit the library's copies. The owner always
  // can, even if the editors list was written without them.
  bool canEdit(String? uid) =>
      uid != null && (uid == ownerId || editors.contains(uid));
}
