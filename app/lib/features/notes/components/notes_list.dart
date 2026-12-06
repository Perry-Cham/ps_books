import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ps_books/core/database/database.dart';
import 'package:ps_books/features/notes/components/notes_tile.dart';
import 'package:ps_books/features/notes/services/notesToDB.dart';
import 'package:ps_books/features/notes/state/notes_state.dart';

final _notesDb = NotesToDB();

/// Builds the list UI from a notes [stream], optionally filtering by title
/// with [searchQuery] and by collection with [collection].
Widget buildNotesFromStream(
  Stream<List<Note>> stream, {
  String searchQuery = '',
  int? collection,
}) {
  return StreamBuilder<List<Note>>(
    stream: stream,
    builder: (context, snapshot) {
      if (snapshot.connectionState == ConnectionState.waiting) {
        return Center(child: CircularProgressIndicator());
      }
      var notes = snapshot.data ?? [];
      if (collection != null) {
        notes = notes.where((n) => n.collection == collection).toList();
      }
      if (searchQuery.isNotEmpty) {
        final query = searchQuery.toLowerCase();
        notes = notes.where((n) {
          return n.title.toLowerCase().contains(query);
        }).toList();
      }
      if (notes.isEmpty) {
        return Center(child: Text("You haven't created any notes"));
      }
      return ListView.builder(
        itemCount: notes.length,
        itemBuilder: (context, index) => NoteTile(note: notes[index]),
      );
    },
  );
}

/// The list of notes shown in the notes screen's side panel.
///
/// Streams all notes (filtered by the collection selected in
/// [NotesState]) by default, or only the notes attached to [bookId] when
/// one is provided. Search and collection filtering are applied on top of
/// the stream data.
class NotesList extends ConsumerWidget {
  final int? bookId;

  const NotesList({super.key, this.bookId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notesState = ref.watch(NotesStateProvider);

    return Column(
      children: [
        Expanded(
          child: bookId != null
              ? buildNotesFromStream(
                  _notesDb.getNotesByBookId(bookId!),
                  searchQuery: notesState.searchQuery,
                )
              : buildNotesFromStream(
                  _notesDb.getAllNotes(),
                  searchQuery: notesState.searchQuery,
                  collection: notesState.filter,
                ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            FloatingActionButton(
              mini: true,
              onPressed: () async {
                final id = await _notesDb.createNewNote(
                  title: 'New Note',
                  bookId: bookId,
                  collection:
                      notesState.filter,
                );
                ref.read(NotesStateProvider.notifier).startEditing(id);
              },
              child: Icon(Icons.add),
            ),
          ],
        ),
      ],
    );
  }
}
