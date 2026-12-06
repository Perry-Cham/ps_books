import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ps_books/core/database/database.dart';
import 'package:ps_books/features/notes/services/notesToDB.dart';
import 'package:ps_books/features/notes/state/notes_state.dart';

/// Chips row for filtering the notes list by collection.
///
/// Shows an "All" chip plus a collection picker fed by the notes database.
class NotesFilterBar extends ConsumerWidget {
  const NotesFilterBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notesState = ref.watch(NotesStateProvider);
    final db = NotesToDB();

    return StreamBuilder<List<Collection>>(
      stream: db.getAllNoteCategories(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return SizedBox.shrink();
        }
        final collections = snapshot.data ?? [];
        return Row(
          children: [
            ActionChip(
              label: Text('All'),
              backgroundColor: notesState.filter == null ? Colors.blue : null,
              labelStyle: TextStyle(
                color: notesState.filter == null ? Colors.white : null,
              ),
              onPressed: () {
                ref.read(NotesStateProvider.notifier).setFilter(null);
              },
            ),
            SizedBox(width: 10),
            PopupMenuButton<int?>(
              initialValue: notesState.filter,
              onSelected: (int? value) {
                ref.read(NotesStateProvider.notifier).setFilter(value);
              },
              constraints: BoxConstraints(maxHeight: 300),
              itemBuilder: (BuildContext context) {
                return collections.map((collection) {
                  return PopupMenuItem<int>(
                    value: collection.id,
                    child: Text(collection.name),
                  );
                }).toList();
              },
              child: Container(
                padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.white24),
                  borderRadius: BorderRadius.circular(20),
                  color: Theme.of(context).popupMenuTheme.color,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      notesState.filter == null || collections.isEmpty
                          ? 'Filter by Collection'
                          : collections
                              .firstWhere(
                                (c) => c.id == notesState.filter,
                                orElse: () => collections.first,
                              )
                              .name,
                    ),
                    Icon(Icons.arrow_drop_down),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
