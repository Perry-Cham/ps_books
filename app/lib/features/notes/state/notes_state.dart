import 'package:flutter_riverpod/flutter_riverpod.dart';

class NotesState {
  int? filter;
  int? editingNoteId;
  int? readingNoteId;
  bool displayEditor;
  String searchQuery;
  NotesState({
    this.filter,
    this.editingNoteId,
    this.readingNoteId,
    this.displayEditor = false,
    this.searchQuery = '',
  });

  NotesState copyWith({
    int? filter,
    int? editingNoteId,
    int? readingNoteId,
    bool? displayEditor,
    String? searchQuery,
  }) {
    return NotesState(
      filter: filter,
      editingNoteId: editingNoteId,
      readingNoteId: readingNoteId,
      displayEditor: displayEditor ?? this.displayEditor,
      searchQuery: searchQuery ?? this.searchQuery,
    );
  }
}

class NotesNotifier extends Notifier<NotesState> {
  @override
  NotesState build() => NotesState();

  void setFilter(int? id) {
    state = NotesState(
      filter: id,
      editingNoteId: state.editingNoteId,
      readingNoteId: state.readingNoteId,
      displayEditor: state.displayEditor,
      searchQuery: state.searchQuery,
    );
  }

  void setSearchQuery(String query) {
    state = NotesState(
      filter: state.filter,
      editingNoteId: state.editingNoteId,
      readingNoteId: state.readingNoteId,
      displayEditor: state.displayEditor,
      searchQuery: query,
    );
  }

  void startEditing(int noteId) {
    state = NotesState(
      filter: state.filter,
      editingNoteId: noteId,
      readingNoteId: null,
      displayEditor: state.displayEditor,
      searchQuery: state.searchQuery,
    );
  }

  void startReading(int noteId) {
    state = NotesState(
      filter: state.filter,
      editingNoteId: null,
      readingNoteId: noteId,
      displayEditor: state.displayEditor,
      searchQuery: state.searchQuery,
    );
  }

  void createNew() {
    state = state.copyWith(displayEditor: true);
  }

  void stopEditing() {
    state = NotesState(
      filter: state.filter,
      editingNoteId: null,
      readingNoteId: state.readingNoteId,
      displayEditor: false,
      searchQuery: state.searchQuery,
    );
  }

  void stopReading() {
    state = NotesState(
      filter: state.filter,
      editingNoteId: state.editingNoteId,
      readingNoteId: null,
      displayEditor: state.displayEditor,
      searchQuery: state.searchQuery,
    );
  }
}

final NotesStateProvider = NotifierProvider<NotesNotifier, NotesState>(
  NotesNotifier.new,
);
