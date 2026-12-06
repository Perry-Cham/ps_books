import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ps_books/features/notes/components/notes_editor.dart';
import 'package:ps_books/features/notes/components/notes_list.dart';
import 'package:ps_books/features/notes/components/notes_renderer.dart';
import 'package:ps_books/features/notes/state/notes_state.dart';

/// Stack-organized notes UI used inside the reader shell.
///
/// [NotesList] sits at the bottom of the stack; when the user selects a
/// note (state populated), the [NotesRenderer] is layered on top for
/// reading, or the [NotesEditor] when editing — with the editor passed the
/// current note's id from state. Backing out of either simply reveals the
/// list again.
class Notes extends ConsumerWidget {
  final int? bookId;

  const Notes({super.key, this.bookId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notesState = ref.watch(NotesStateProvider);

    return Stack(
      children: [
        NotesList(bookId: bookId),
        if (notesState.editingNoteId != null || notesState.displayEditor)
          NotesEditor(
            noteId: notesState.editingNoteId,
            onBack: () => ref.read(NotesStateProvider.notifier).stopEditing(),
          ),
        if (notesState.readingNoteId != null)
          NotesRenderer(
            noteId: notesState.readingNoteId!,
            onBack: () => ref.read(NotesStateProvider.notifier).stopReading(),
          ),
      ],
    );
  }
}
