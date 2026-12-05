import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shelf_snap/core/config/api_config.dart';
import 'package:shelf_snap/features/library/models/book_model.dart';
import 'package:shelf_snap/features/library/models/genre.dart';

// Asks the API's /tag-genres route for each book's genres, from our fixed
// list. The API answers from a cache shared by everyone when it can, so a
// book someone else already added costs no model call.
class GenreTaggingService {
  final _baseUrl = ApiConfig.baseUrl;

  // The API's limit per request; a bigger list goes in several
  static const _maxBooksPerRequest = 40;

  // The API gives up on its models after about 25 s
  static const Duration _timeout = Duration(seconds: 30);

  // The API cuts descriptions to this anyway, so don't send more
  static const _maxDescriptionLength = 300;

  Map<String, dynamic> _toJson(BookModel book) {
    final description = book.description;
    return {
      'key': book.readingKey,
      'title': book.title,
      'authors': book.authors,
      'description': description != null &&
              description.length > _maxDescriptionLength
          ? description.substring(0, _maxDescriptionLength)
          : description,
      'categories': book.categories,
    };
  }

  Future<List<List<Genre>>> _tagChunk(
    List<BookModel> books,
    String idToken,
  ) async {
    final response = await http
        .post(
          Uri.parse('$_baseUrl/tag-genres'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $idToken',
          },
          body: jsonEncode({'books': books.map(_toJson).toList()}),
        )
        .timeout(_timeout);

    if (response.statusCode != 200) {
      debugPrint('[Genres] Failed ${response.statusCode}: ${response.body}');
      throw Exception('Could not get genres right now');
    }

    final decoded = jsonDecode(response.body);
    final lists = decoded is Map && decoded['genres'] is List
        ? decoded['genres'] as List
        : const [];
    if (lists.length != books.length) {
      throw Exception('Could not get genres right now');
    }
    return [for (final raw in lists) Genre.listFrom(raw)];
  }

  // Genres for each of [books], in the same order; an empty list means the
  // model didn't know that book. Books need a title. Throws on failure.
  Future<List<List<Genre>>> tagGenres(List<BookModel> books) async {
    if (books.isEmpty) return const [];

    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw Exception('Sign in to get genres');
    final idToken = await user.getIdToken();
    if (idToken == null) throw Exception('Sign in to get genres');

    final genres = <List<Genre>>[];
    for (var i = 0; i < books.length; i += _maxBooksPerRequest) {
      final chunk = books.skip(i).take(_maxBooksPerRequest).toList();
      genres.addAll(await _tagChunk(chunk, idToken));
    }
    return genres;
  }
}
