import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shelf_snap/core/widgets/confirm_dialog.dart';
import 'package:shelf_snap/core/widgets/language_sheet.dart';
import 'package:shelf_snap/features/auth/services/auth_service.dart';
import 'package:shelf_snap/core/theme/app_colors.dart';
import 'package:shelf_snap/core/utils/date_format.dart';
import 'package:shelf_snap/core/utils/languages.dart';
import 'package:shelf_snap/core/utils/rupees.dart';
import 'package:shelf_snap/core/utils/snackbar.dart';
import 'package:shelf_snap/core/widgets/section_card.dart';
import 'package:shelf_snap/core/widgets/text_dialog.dart';
import 'package:shelf_snap/features/lending/models/loan_model.dart';
import 'package:shelf_snap/features/lending/providers/loan_provider.dart';
import 'package:shelf_snap/features/lending/repositories/loan_repository.dart';
import 'package:shelf_snap/features/lending/sheets/request_loan_sheet.dart';
import 'package:shelf_snap/features/lending/widgets/book_loans_section.dart';
import 'package:shelf_snap/features/library/models/book_model.dart';
import 'package:shelf_snap/features/library/models/library_model.dart';
import 'package:shelf_snap/features/library/providers/library_provider.dart';
import 'package:shelf_snap/features/library/sheets/edit_book_sheet.dart';
import 'package:shelf_snap/features/library/sheets/edit_isbn_sheet.dart';
import 'package:shelf_snap/features/library/widgets/status_dropdown.dart';
import 'package:shelf_snap/features/library/widgets/wikipedia_card.dart';
import 'package:shelf_snap/features/reading/models/reading_log_model.dart';
import 'package:shelf_snap/features/reading/providers/reading_log_provider.dart';
import 'package:shelf_snap/features/reading/screens/reading_log_detail_screen.dart';

class BookDetailScreen extends ConsumerStatefulWidget {
  final BookModel book;
  // Opens the save sheet; resolves to true once saved. Null hides the button.
  final Future<bool> Function()? onAdd;
  const BookDetailScreen({super.key, required this.book, this.onAdd});

  @override
  ConsumerState<BookDetailScreen> createState() => _BookDetailScreenState();
}

class _BookDetailScreenState extends ConsumerState<BookDetailScreen> {
  bool _removing = false;
  bool _summaryExpanded = false;
  bool _added = false; // saved from this page, so Add is turned off
  bool _changingCopies = false; // a copy count write is on its way
  bool _selling = false; // a sale, or putting one back, is on its way

  // One copy more or fewer of this library book. The live book shows the
  // new count once the write lands locally.
  Future<void> _changeCopies(int by) async {
    final libraryId = widget.book.libraryId;
    final bookId = widget.book.id;
    if (libraryId == null || bookId == null || _changingCopies) return;

    final repository = ref.read(libraryRepositoryProvider);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _changingCopies = true);
    try {
      if (by > 0) {
        await repository.addCopy(libraryId, bookId);
      } else {
        await repository.removeCopy(libraryId, bookId);
      }
    } catch (e) {
      debugPrint('changeCopies failed: $e');
      messenger.showError("Couldn't change the copies, check your connection");
    } finally {
      if (mounted) setState(() => _changingCopies = false);
    }
  }

  Future<void> _add(Future<bool> Function() onAdd) async {
    final saved = await onAdd();
    if (saved && mounted) setState(() => _added = true);
  }

  // Asks which library when more than one has the book
  Future<(LibraryModel, BookModel)?> _pickLibrary(
    List<(LibraryModel, BookModel)> targets,
  ) {
    return showModalBottomSheet<(LibraryModel, BookModel)>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
              child: Text(
                'Add a copy to',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            for (final t in targets)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                leading: const Icon(Icons.local_library_outlined),
                title: Text(t.$1.name),
                subtitle: Text(
                  t.$2.noOfCopies == 1
                      ? '1 copy on the shelf'
                      : '${t.$2.noOfCopies} copies on the shelf',
                ),
                onTap: () => Navigator.pop(context, t),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  // One more copy of the edition already in that library. The In your
  // libraries card shows the new count, so it can be tapped again.
  Future<void> _addCopy(List<(LibraryModel, BookModel)> targets) async {
    final target = targets.length == 1
        ? targets.first
        : await _pickLibrary(targets);
    if (target == null || !mounted) return;

    final (library, copy) = target;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(libraryRepositoryProvider).addCopy(library.id!, copy.id!);
      messenger.showMessage('Added another copy to ${library.name}');
    } catch (e) {
      debugPrint('addCopy failed: $e');
      messenger.showError("Couldn't add the copy, check your connection");
    }
  }

  // Removes one copy, or the whole book when it's the last copy
  Future<void> _remove() async {
    final book = widget.book;
    final libraryId = book.libraryId;
    final bookId = book.id;

    if (libraryId == null || bookId == null || _removing) return;

    setState(() => _removing = true);
    try {
      await ref.read(libraryRepositoryProvider).deleteBook(libraryId, bookId);
      if (!mounted) return;

      // Shown before popping; the app-wide messenger keeps it on screen
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              book.noOfCopies > 1
                  ? 'Removed one copy of ${book.title}'
                  : 'Removed ${book.title} from library',
            ),
          ),
        );
      Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      setState(() => _removing = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: const Text("Couldn't remove book, check your connection"),
            backgroundColor: AppColors.error,
          ),
        );
    }
  }

  // The log stream shows the new status as soon as it's written locally
  Future<void> _onStatusChanged(BookStatus status) async {
    final userId = AuthService().currentUser?.uid;
    final readingKey = widget.book.readingKey;
    if (userId == null || readingKey == null) return;

    // Picking the current status isn't a blocked move, so skip it here
    final current = ref
        .read(readingLogProvider(readingKey))
        .valueOrNull
        ?.status;
    if (status == current) return;

    try {
      final saved = await ref
          .read(readingLogRepositoryProvider)
          .updateStatus(status, widget.book, userId);
      if (!saved && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showMessage("Can't move this book back to ${status.label}");
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showError("Couldn't update status, check your connection");
    }
  }

  // Asks how the copy was acquired; the live book shows the saved text
  Future<void> _editAcquisition(String? current) async {
    final libraryId = widget.book.libraryId;
    final bookId = widget.book.id;

    if (libraryId == null || bookId == null) return;

    final text = await showTextDialog(
      context,
      title: 'Acquired',
      initial: current,
      hint: 'Bought at Crossword',
      suggestions: const ['Bought', 'Gift from', 'Borrowed from'],
    );
    if (text == null || !mounted) return; // cancelled

    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(libraryRepositoryProvider)
          .updateAcquisition(libraryId, bookId, text);
    } catch (e) {
      debugPrint('updateAcquisition failed: $e');
      messenger.showError("Couldn't save, check your connection");
    }
  }

  Future<void> _editOriginalLanguage(String? current) async {
    final libraryId = widget.book.libraryId;
    final bookId = widget.book.id;

    if (libraryId == null || bookId == null) return;

    final code = await showLanguageSheet(
      context,
      title: "Original language",
      current: current,
    );

    if (code == null || !mounted) return; // dismissed

    final messenger = ScaffoldMessenger.of(context);

    try {
      await ref
          .read(libraryRepositoryProvider)
          .updateOriginalLanguage(
            libraryId,
            bookId,
            code.isEmpty ? null : code,
          );
    } catch (e) {
      debugPrint('updateOriginalLanguage failed: $e');
      messenger.showError("Couldn't save, check your connection");
    }
  }

  // An empty field clears the price
  Future<void> _editPrice(int? current) async {
    final libraryId = widget.book.libraryId;
    final bookId = widget.book.id;

    if (libraryId == null || bookId == null) return;

    final text = await showTextDialog(
      context,
      title: 'Asking price',
      message: 'Shown on the public page. Leave it empty for no price.',
      initial: current?.toString(),
      hint: 'Price',
      prefixText: '₹ ',
      numeric: true,
    );
    if (text == null || !mounted) return; // cancelled

    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(libraryRepositoryProvider)
          .updatePrice(libraryId, bookId, int.tryParse(text));
    } catch (e) {
      debugPrint('updatePrice failed: $e');
      messenger.showError("Couldn't save, check your connection");
    }
  }

  // Asks what the copy went for (optional, starting from the asking price),
  // then sells it. Undo on the snackbar puts the book back as it was.
  Future<void> _sellCopy(BookModel book) async {
    final libraryId = book.libraryId;
    final bookId = book.id;
    if (libraryId == null || bookId == null || _selling) return;

    final last = book.noOfCopies == 1;
    final text = await showTextDialog(
      context,
      title: 'Mark a copy as sold',
      message: last
          ? 'This is the last copy, so the book leaves the public page.'
          : null,
      initial: book.price?.toString(),
      hint: 'Sold for (optional)',
      prefixText: '₹ ',
      numeric: true,
      action: 'Mark sold',
    );
    if (text == null || !mounted) return; // cancelled
    final soldPrice = int.tryParse(text);

    final repository = ref.read(libraryRepositoryProvider);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _selling = true);
    try {
      await repository.sellCopy(libraryId, book, soldPrice: soldPrice);
      messenger.showUndo(
        last ? 'Marked as sold' : 'Marked one copy as sold',
        onUndo: () async {
          try {
            await repository.undoSale(
              libraryId,
              bookId,
              soldPrice: soldPrice,
              soldOut: last,
              visibility: book.visibility,
              previousSoldPrice: book.soldPrice,
              previousSoldAt: book.soldAt,
            );
          } catch (e) {
            debugPrint('undoSale failed: $e');
            messenger.showError("Couldn't undo, check your connection");
          }
        },
      );
    } catch (e) {
      debugPrint('sellCopy failed: $e');
      messenger.showError("Couldn't mark it sold, check your connection");
    } finally {
      if (mounted) setState(() => _selling = false);
    }
  }

  // A sold book back on the shelf with one copy, its sale taken off the
  // library's totals. For a sale made by mistake after the snackbar's gone.
  Future<void> _putBack(BookModel book) async {
    final libraryId = book.libraryId;
    final bookId = book.id;
    if (libraryId == null || bookId == null || _selling) return;

    final confirmed = await showConfirmDialog(
      context,
      icon: Icons.undo_rounded,
      title: 'Put back on the shelf?',
      message:
          'The sale is taken off your totals and the book shows on the '
          'public page again.',
      confirmLabel: 'Put back',
    );
    if (!confirmed || !mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    setState(() => _selling = true);
    try {
      await ref
          .read(libraryRepositoryProvider)
          .undoSale(
            libraryId,
            bookId,
            soldPrice: book.soldPrice,
            soldOut: true,
          );
      messenger.showMessage('Back on the shelf');
    } catch (e) {
      debugPrint('putBack failed: $e');
      messenger.showError("Couldn't put it back, check your connection");
    } finally {
      if (mounted) setState(() => _selling = false);
    }
  }

  // The live book flips the switch once the write lands locally
  Future<void> _setPrivate(bool private) async {
    final libraryId = widget.book.libraryId;
    final bookId = widget.book.id;
    if (libraryId == null || bookId == null) return;

    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(libraryRepositoryProvider)
          .updateVisibility(
            libraryId,
            bookId,
            private ? BookVisibility.private : BookVisibility.public,
          );
      messenger.showMessage(
        private ? 'Hidden from viewers' : 'Visible to everyone in the library',
      );
    } catch (e) {
      debugPrint('updateVisibility failed: $e');
      messenger.showError("Couldn't save, check your connection");
    }
  }

  void _openLog(String readingKey) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ReadingLogDetailScreen(readingKey: readingKey),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    // Saved books follow their doc, so edits show straight away.
    // Search books have no ids and show what was passed in.
    final libraryId = widget.book.libraryId;
    final bookId = widget.book.id;
    final live = libraryId == null || bookId == null
        ? null
        : ref
              .watch(
                libraryBookProvider((libraryId: libraryId, bookId: bookId)),
              )
              .valueOrNull;
    final book = live ?? widget.book;

    // Only editors see and change the copy's details. False for search
    // books and while the library loads.
    final library = libraryId == null
        ? null
        : ref.watch(libraryProvider(libraryId)).valueOrNull;
    final canEdit = library?.canEdit(AuthService().currentUser?.uid) ?? false;
    // A saved copy an editor can change, like adding or fixing its ISBN
    final canEditCopy = canEdit && bookId != null;
    // Selling controls show only while the library sells and is open
    final selling = library?.isSelling ?? false;

    // Books without a title or author have no key, so they can't be tracked
    final readingKey = book.readingKey;
    final log = readingKey == null
        ? null
        : ref.watch(readingLogProvider(readingKey)).valueOrNull;

    // Search books only: which libraries the user owns or edits already
    // have this book, in any edition. A library book already knows where it
    // lives. The edition streams are live, so a library this page just
    // saved to joins the list and can take more copies.
    final uid = AuthService().currentUser?.uid;
    final owned = <(LibraryModel, List<BookModel>)>[];
    if (bookId == null && readingKey != null && uid != null) {
      final libraries =
          ref.watch(editableLibrariesProvider(uid)).valueOrNull ?? const [];
      for (final library in libraries) {
        final id = library.id;
        if (id == null) continue;
        final editions =
            ref
                .watch(
                  ownedEditionsProvider((
                    libraryId: id,
                    readingKey: readingKey,
                  )),
                )
                .valueOrNull ??
            const [];
        if (editions.isNotEmpty) owned.add((library, editions));
      }
    }
    // Where Add another copy goes in each library: this edition if it's on
    // the shelf, otherwise the first one
    final targets = [
      for (final (library, editions) in owned)
        (
          library,
          editions.firstWhere(
            (b) => book.isbn != null && b.isbn == book.isbn,
            orElse: () => editions.first,
          ),
        ),
    ];

    final muted = textTheme.bodyMedium?.copyWith(
      color: AppColors.textSecondary,
    );
    // Google Books sends 0 when it doesn't know
    final pageCount = (book.pageCount ?? 0) > 0 ? book.pageCount : null;
    final description = book.description;
    // The original language only adds something when this edition differs
    final original = book.originalLanguage;
    final translatedFrom =
        original != null && original != book.language?.toLowerCase()
        ? original
        : null;
    final hasDetails =
        book.publisher != null ||
        book.publishedDate != null ||
        book.language != null ||
        translatedFrom != null ||
        book.isbn != null ||
        canEditCopy;

    final coverUrl = book.coverUrl;
    const placeholder = ColoredBox(
      color: AppColors.surfaceMuted,
      child: Center(child: Icon(Icons.book, size: 40, color: AppColors.hint)),
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Book Details'),
        titleTextStyle: textTheme.titleMedium,
        titleSpacing: 0,
        // A thin line between the bar and the page
        shape: const Border(bottom: BorderSide(color: AppColors.border)),
        actions: [
          // Only saved books opened from a library can be removed
          if (bookId != null && libraryId != null)
            PopupMenuButton<void>(
              enabled: !_removing,
              itemBuilder: (_) => [
                // The live book, so the sheet starts from the latest edit
                if (canEditCopy)
                  PopupMenuItem(
                    onTap: () => EditBookSheet.show(context, book),
                    child: const ListTile(
                      leading: Icon(Icons.edit_outlined),
                      title: Text('Edit details'),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                PopupMenuItem(
                  onTap: _remove,
                  child: const ListTile(
                    leading: Icon(
                      Icons.delete_outline_rounded,
                      color: AppColors.error,
                    ),
                    title: Text(
                      'Remove from library',
                      style: TextStyle(color: AppColors.error),
                    ),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              ],
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      width: 128,
                      height: 192,
                      child: coverUrl == null
                          ? placeholder
                          : Image.network(
                              coverUrl,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => placeholder,
                            ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(book.title, style: textTheme.titleLarge),
                        if (book.subtitle != null)
                          Text(book.subtitle!, style: textTheme.titleSmall),
                        const SizedBox(height: 4),
                        Text(book.authorLine ?? 'Unknown author', style: muted),
                        if (pageCount != null) ...[
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              const Icon(
                                Icons.menu_book_outlined,
                                size: 18,
                                color: AppColors.textSecondary,
                              ),
                              const SizedBox(width: 6),
                              Text('$pageCount pages', style: muted),
                            ],
                          ),
                        ],
                        const SizedBox(height: 12),
                        StatusDropdown(
                          value: log?.status,
                          onChanged: readingKey == null
                              ? null
                              : _onStatusChanged,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // Grouped under headings: you, this copy (or borrowing it), your
            // other libraries, then the book itself. The heading's space
            // separates groups; cards inside one sit close together.
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Only books on the reading list have something to show
                  if (log != null && readingKey != null) ...[
                    _GroupHeading(
                      'Your reading',
                      trailing: TextButton(
                        onPressed: () => _openLog(readingKey),
                        child: const Text('Open Log'),
                      ),
                    ),
                    SectionCard(child: _ReadingSummary(log: log)),
                  ],

                  // Viewers can ask to borrow; editors manage the copy and
                  // its loans instead. Only editors see the copy's details;
                  // each row is tapped to edit.
                  if (library != null &&
                      !canEdit &&
                      libraryId != null &&
                      bookId != null)
                    _BorrowCard(book: book, library: library),
                  if (canEdit) ...[
                    const _GroupHeading('This copy'),
                    SectionCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // A sold book has no copies or loans, only its sale
                          if (libraryId != null &&
                              bookId != null &&
                              book.isSold) ...[
                            _InfoRow(label: 'Sold', value: book.soldLine),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                onPressed: _selling
                                    ? null
                                    : () => _putBack(book),
                                icon: const Icon(Icons.undo_rounded),
                                label: const Text('Put back on the shelf'),
                                style: TextButton.styleFrom(
                                  padding: EdgeInsets.zero,
                                ),
                              ),
                            ),
                            const Divider(height: 24),
                          ] else if (libraryId != null && bookId != null) ...[
                            _CopiesRow(
                              copies: book.noOfCopies,
                              lent: book.lentCount,
                              busy: _changingCopies,
                              onAdd: () => _changeCopies(1),
                              onRemove: () => _changeCopies(-1),
                            ),
                            BookLoansSection(libraryId: libraryId, book: book),
                            // Only copies on the shelf can be sold
                            if (selling) ...[
                              _InfoRow(
                                label: 'Asking price',
                                value: switch (book.price) {
                                  null => null,
                                  final price => rupees(price),
                                },
                                placeholder: 'Add',
                                onTap: () => _editPrice(book.price),
                              ),
                              const SizedBox(height: 8),
                              OutlinedButton.icon(
                                onPressed: _selling || book.availableCopies < 1
                                    ? null
                                    : () => _sellCopy(book),
                                icon: const Icon(Icons.sell_outlined),
                                label: Text(
                                  book.availableCopies < 1
                                      ? 'Every copy is lent out'
                                      : 'Mark a copy as sold',
                                ),
                              ),
                            ],
                            const Divider(height: 24),
                          ],
                          _InfoRow(
                            label: 'Acquired',
                            value: book.acquisition,
                            placeholder: 'Add',
                            onTap: () => _editAcquisition(book.acquisition),
                          ),
                          _InfoRow(
                            label: 'Original language',
                            value: switch (book.originalLanguage) {
                              null => null,
                              final code => languageName(code),
                            },
                            placeholder: 'Add',
                            onTap: () =>
                                _editOriginalLanguage(book.originalLanguage),
                          ),
                          // Sold books are already hidden; flipping this
                          // would put a book with no copies back on show
                          if (!book.isSold)
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                'Private',
                                style: textTheme.bodyMedium,
                              ),
                              subtitle: Text(
                                'Only editors can see it',
                                style: textTheme.bodySmall?.copyWith(
                                  color: AppColors.textSecondary,
                                ),
                              ),
                              value: book.isPrivate,
                              onChanged: _setPrivate,
                            ),
                        ],
                      ),
                    ),
                  ],

                  if (owned.isNotEmpty) ...[
                    const _GroupHeading('In your libraries'),
                    _InLibrariesCard(owned: owned, isbn: book.isbn),
                  ],

                  const _GroupHeading('About the book'),
                  // The summary is reading, not a setting, so it sits on
                  // the page rather than in a card
                  if (description == null)
                    Text('No summary available.', style: muted)
                  else ...[
                    Text(
                      description,
                      maxLines: _summaryExpanded ? null : 4,
                      overflow: _summaryExpanded ? null : TextOverflow.ellipsis,
                    ),
                    // Short summaries fit in four lines anyway
                    if (description.length > 200)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: () => setState(
                            () => _summaryExpanded = !_summaryExpanded,
                          ),
                          style: TextButton.styleFrom(
                            padding: EdgeInsets.zero,
                            minimumSize: const Size(0, 36),
                          ),
                          child: Text(
                            _summaryExpanded ? 'Show less' : 'Read more',
                          ),
                        ),
                      ),
                  ],

                  if (hasDetails || book.categories.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    SectionCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (book.publisher != null)
                            _InfoRow(label: 'Publisher', value: book.publisher),
                          if (book.publishedDate != null)
                            _InfoRow(
                              label: 'Published',
                              value: book.publishedDate,
                            ),
                          if (book.language case final language?)
                            _InfoRow(
                              label: 'Language',
                              value: languageName(language),
                            ),
                          if (translatedFrom != null)
                            _InfoRow(
                              label: 'Translated from',
                              value: languageName(translatedFrom),
                            ),
                          // Editors always see it, so a missing ISBN can be added
                          if (book.isbn != null || canEditCopy)
                            _InfoRow(
                              label: 'ISBN',
                              value: book.isbn,
                              placeholder: 'Add',
                              onTap: canEditCopy
                                  ? () => EditIsbnSheet.show(context, book)
                                  : null,
                            ),
                          if (book.categories.isNotEmpty) ...[
                            if (hasDetails) const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (final category in book.categories)
                                  Chip(label: Text(category)),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],

                  WikipediaCard(book: book),
                ],
              ),
            ),
          ],
        ),
      ),
      // No onAdd means the page can't save this edition (a friend's book has
      // too little data), but a copy of a book you own can still be added
      bottomNavigationBar: widget.onAdd == null && targets.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Stacked, since side by side each is too narrow for its label
                    if (targets.isNotEmpty)
                      FilledButton.icon(
                        onPressed: () => _addCopy(targets),
                        icon: const Icon(Icons.add),
                        label: const Text('Add another copy'),
                      ),
                    if (widget.onAdd case final onAdd?) ...[
                      if (targets.isNotEmpty) const SizedBox(height: 8),
                      // Off once saved, so a second tap can't save it twice
                      if (targets.isEmpty)
                        FilledButton.icon(
                          onPressed: _added ? null : () => _add(onAdd),
                          icon: Icon(_added ? Icons.check_rounded : Icons.add),
                          label: Text(_added ? 'Added' : 'Add to Library'),
                        )
                      else
                        OutlinedButton.icon(
                          onPressed: _added ? null : () => _add(onAdd),
                          icon: Icon(
                            _added
                                ? Icons.check_rounded
                                : Icons.library_add_outlined,
                          ),
                          label: Text(_added ? 'Added' : 'Add this edition'),
                        ),
                    ],
                  ],
                ),
              ),
            ),
    );
  }
}

// Names a group of cards on the page; the space above it is what
// separates one group from the next
class _GroupHeading extends StatelessWidget {
  final String text;
  final Widget? trailing;

  const _GroupHeading(this.text, {this.trailing});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 8),
      // Fixed height so headings with and without a button line up
      child: SizedBox(
        height: 40,
        child: Row(
          children: [
            Expanded(
              child: Text(text, style: Theme.of(context).textTheme.titleMedium),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

// Libraries that already have this book; a row opens that library's copy,
// the same edition when there is one
class _InLibrariesCard extends StatelessWidget {
  final List<(LibraryModel, List<BookModel>)> owned;
  final String? isbn;

  const _InLibrariesCard({required this.owned, required this.isbn});

  // "2 copies" or "1 copy · different edition"
  String _copiesLine(List<BookModel> editions) {
    final copies = editions.fold(0, (sum, b) => sum + b.noOfCopies);
    final text = copies == 1 ? '1 copy' : '$copies copies';
    final same = isbn != null && editions.any((b) => b.isbn == isbn);
    return same ? text : '$text · different edition';
  }

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(color: AppColors.textSecondary);

    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (library, editions) in owned)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(library.name),
              subtitle: Text(_copiesLine(editions), style: muted),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => BookDetailScreen(
                    book: editions.firstWhere(
                      (b) => isbn != null && b.isbn == isbn,
                      orElse: () => editions.first,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// A label on the left and its value on the right. With onTap, the row
// can be tapped to edit and shows the placeholder when there's no value.
class _InfoRow extends StatelessWidget {
  final String label;
  final String? value;
  final String placeholder;
  final VoidCallback? onTap;

  const _InfoRow({
    required this.label,
    required this.value,
    this.placeholder = 'Not set',
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final value = this.value;
    final onTap = this.onTap;

    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Text(label, style: textTheme.bodyMedium),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              value ?? placeholder,
              textAlign: TextAlign.end,
              style: textTheme.bodyMedium?.copyWith(
                color: value == null && onTap != null
                    ? AppColors.primary
                    : AppColors.textSecondary,
              ),
            ),
          ),
          if (onTap != null) ...[
            const SizedBox(width: 8),
            const Icon(Icons.edit_outlined, size: 18, color: AppColors.primary),
          ],
        ],
      ),
    );

    if (onTap == null) return row;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: row,
    );
  }
}

// How many copies are on the shelf, with buttons to change it. Fewer stops
// at one copy (Remove from library takes the last) and at the copies lent.
class _CopiesRow extends StatelessWidget {
  final int copies;
  final int lent;
  final bool busy;
  final VoidCallback onAdd;
  final VoidCallback onRemove;

  const _CopiesRow({
    required this.copies,
    required this.lent,
    required this.busy,
    required this.onAdd,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final canRemove = !busy && copies > 1 && copies > lent;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Copies', style: textTheme.bodyMedium),
                if (lent > 0)
                  Text(
                    '$lent lent out',
                    style: textTheme.bodySmall?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            onPressed: canRemove ? onRemove : null,
            icon: const Icon(Icons.remove_rounded),
            tooltip: 'One copy fewer',
          ),
          SizedBox(
            width: 32,
            child: Text(
              '$copies',
              textAlign: TextAlign.center,
              style: textTheme.titleMedium,
            ),
          ),
          IconButton(
            onPressed: busy ? null : onAdd,
            icon: const Icon(Icons.add_rounded),
            tooltip: 'One more copy',
          ),
        ],
      ),
    );
  }
}

// The viewer's side of lending: ask for the book, or follow their request
class _BorrowCard extends ConsumerWidget {
  final BookModel book;
  final LibraryModel library;

  const _BorrowCard({required this.book, required this.library});

  Future<void> _ask(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final sent = await showRequestLoanSheet(
      context,
      book: book,
      library: library,
    );
    if (sent == true) messenger.showMessage('Request sent');
  }

  Future<void> _cancel(
    BuildContext context,
    WidgetRef ref,
    LoanModel loan,
  ) async {
    final userId = AuthService().currentUser?.uid;
    final loanId = loan.id;
    if (userId == null || loanId == null) return;

    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(loanRepositoryProvider).cancelLoan(loanId, userId);
      messenger.showMessage('Request cancelled');
    } catch (e) {
      debugPrint('cancelLoan failed: $e');
      messenger.showError(
        loanErrorText(e, "Couldn't cancel, check your connection"),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final textTheme = Theme.of(context).textTheme;
    final muted = textTheme.bodyMedium?.copyWith(
      color: AppColors.textSecondary,
    );

    final loanAsync = ref.watch(
      myBookLoanProvider((libraryId: library.id!, bookId: book.id!)),
    );
    // Nothing until we know, so the button doesn't flash before a request
    if (!loanAsync.hasValue) return const SizedBox.shrink();
    final loan = loanAsync.value;

    String? dates(DateTime? from, DateTime? to) => switch ((from, to)) {
      (null, null) => null,
      (final f?, null) => 'Wants it from ${dayMonth(f)}',
      (null, final t?) => 'Wants it until ${dayMonth(t)}',
      (final f?, final t?) => 'Wants it ${dayMonth(f)} – ${dayMonth(t)}',
    };

    final cancelButton = loan == null
        ? null
        : TextButton(
            onPressed: () => _cancel(context, ref, loan),
            style: TextButton.styleFrom(foregroundColor: AppColors.error),
            child: const Text('Cancel'),
          );

    final (title, trailing, child) = switch (loan?.status) {
      LoanStatus.requested => (
        'Requested',
        cancelButton,
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Waiting for the owner to answer', style: muted),
            if (dates(loan!.collectOn, loan.dueOn) case final text?) ...[
              const SizedBox(height: 4),
              Text(text, style: muted),
            ],
          ],
        ),
      ),
      LoanStatus.approved => (
        'Approved',
        cancelButton,
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Collect it from the owner', style: muted),
            if (loan!.dueOn case final due?) ...[
              const SizedBox(height: 4),
              Text('Return by ${dayMonth(due)}', style: muted),
            ],
            if (loan.responseNote case final note?) ...[
              const SizedBox(height: 4),
              Text('“$note”', style: muted),
            ],
          ],
        ),
      ),
      LoanStatus.lent => (
        'Borrowed',
        null,
        Text(
          [
            'You have this book',
            if (loan!.lentOn case final lent?) 'since ${dayMonth(lent)}',
            if (loan.dueOn case final due?)
              loan.isOverdue
                  ? '· overdue since ${dayMonth(due)}'
                  : '· return by ${dayMonth(due)}',
          ].join(' '),
          style: loan.isOverdue
              ? textTheme.bodyMedium?.copyWith(color: AppColors.error)
              : muted,
        ),
      ),
      // No open loan
      _ => (
        'Borrow',
        null,
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              book.availableCopies > 0
                  ? '${book.availableCopies} of ${book.noOfCopies} '
                        '${book.noOfCopies == 1 ? 'copy' : 'copies'} available'
                  : 'All copies are out, but you can still ask',
              style: muted,
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: () => _ask(context),
              icon: const Icon(Icons.handshake_outlined),
              label: const Text('Ask to borrow'),
            ),
          ],
        ),
      ),
    };

    // The state is the group's heading, with Cancel beside it
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _GroupHeading(title, trailing: trailing),
        SectionCard(child: child),
      ],
    );
  }
}

// The latest read in one line, with a bar when progress is known
class _ReadingSummary extends StatelessWidget {
  final ReadingLogModel log;

  const _ReadingSummary({required this.log});

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(color: AppColors.textSecondary);
    final read = log.latestRead;

    // Want to read has no read yet
    if (read == null) {
      return Text('On your Want to read list', style: muted);
    }

    final fraction = read.fraction(log.pageCount);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text(log.status.label, style: muted)),
            if (fraction != null)
              SoftPill(label: '${(fraction * 100).round()}%'),
          ],
        ),
        if (fraction != null) ...[
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: fraction,
              minHeight: 6,
              color: AppColors.primary,
              backgroundColor: AppColors.border,
            ),
          ),
        ],
      ],
    );
  }
}
