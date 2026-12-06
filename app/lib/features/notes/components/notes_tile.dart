import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ps_books/core/database/database.dart';
import 'package:ps_books/features/notes/services/notesToDB.dart';
import 'package:ps_books/features/notes/state/notes_state.dart';

final _notesDb = NotesToDB();

/// A single note row in the notes list.
///
/// Tapping the tile opens the note for reading; the trailing actions edit
/// and delete it. The tile is highlighted while the note it represents is
/// the one currently selected in [NotesState].
class NoteTile extends ConsumerWidget {
  final Note note;

  const NoteTile({super.key, required this.note});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notesState = ref.watch(NotesStateProvider);
    final isSelected =
        notesState.readingNoteId == note.id ||
        notesState.editingNoteId == note.id;

    return ListTile(
      selected: isSelected,
      selectedTileColor: Theme.of(context).colorScheme.primary.withOpacity(0.15),
      title: Text(note.title),
      onTap: () {
        ref.read(NotesStateProvider.notifier).startReading(note.id);
      },
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: Icon(Icons.edit, color: Colors.blue),
            onPressed: () {
              ref.read(NotesStateProvider.notifier).startEditing(note.id);
            },
          ),
          IconButton(
            icon: Icon(Icons.delete, color: Colors.red),
            onPressed: () async {
              await _notesDb.deleteNote(note.id);
            },
          ),
        ],
      ),
    );
  }
}
