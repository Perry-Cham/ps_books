import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ps_books/features/notes/components/notes_editor.dart';
import 'package:ps_books/features/notes/components/notes_filter_bar.dart';
import 'package:ps_books/features/notes/components/notes_list.dart';
import 'package:ps_books/features/notes/components/notes_renderer.dart';
import 'package:ps_books/features/notes/components/nothing_selected.dart';
import 'package:ps_books/features/notes/state/notes_state.dart';

/// The notes screen.
///
/// Two-pane master/detail layout:
///  - The left pane is the notes menu: a search bar, the collection filter
///    bar underneath it, and the full notes list by default. With no note
///    selected it takes half of the screen; once a note is selected it
///    shrinks to a quarter.
///  - The right pane shows a centered placeholder (a quarter of the screen)
///    with an icon while nothing is selected. When the notes state holds a
///    selected note, the placeholder is replaced by the [NotesRenderer] —
///    or the [NotesEditor], when the state is in editing mode, which is
///    passed the id of the current note.
class NotesScreen extends ConsumerWidget {
  final int? bookId;

  const NotesScreen({super.key, this.bookId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notesState = ref.watch(NotesStateProvider);
    final isEditing =
        notesState.editingNoteId != null || notesState.displayEditor;
    final hasSelection = isEditing || notesState.readingNoteId != null;

    return LayoutBuilder(
      builder: (context, constraints) {
        final screenWidth = constraints.maxWidth;

        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeInOut,
              width: screenWidth * (hasSelection ? 1 / 4 : 1 / 2),
              child: _NotesSidePanel(bookId: bookId),
            ),
            Expanded(
              child: notesState.editingNoteId != null || notesState.displayEditor
                  ? NotesEditor(
                      // The editor receives the current note's state: when a
                      // note id is set it edits that note; a null id starts a
                      // brand new note.
                      noteId: notesState.editingNoteId,
                      onBack: () =>
                          ref.read(NotesStateProvider.notifier).stopEditing(),
                    )
                  : notesState.readingNoteId != null
                  ? NotesRenderer(
                      noteId: notesState.readingNoteId!,
                      onBack: () =>
                          ref.read(NotesStateProvider.notifier).stopReading(),
                    )
                  : const NotesEmptySelection(),
            ),
          ],
        );
      },
    );
  }
}

/// The left-hand menu of the notes screen.
class _NotesSidePanel extends ConsumerWidget {
  final int? bookId;

  const _NotesSidePanel({this.bookId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: EdgeInsets.all(10),
      child: Column(
        spacing: 15,
        children: [
          TextField(
            decoration: InputDecoration(
              hintText: 'Search notes',
              prefixIcon: Icon(Icons.search),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              isDense: true,
            ),
            onChanged: (query) {
              ref.read(NotesStateProvider.notifier).setSearchQuery(query);
            },
          ),
          const NotesFilterBar(),
          Expanded(child: NotesList(bookId: bookId)),
        ],
      ),
    );
  }
}
