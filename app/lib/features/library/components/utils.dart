import 'package:ps_books/core/database/database.dart';
import 'package:ps_books/features/library/services/bookToDb.dart';


Future<void> addToCollection(String collectionName, int bookId) async {
  Collection? collection = await BookToDb().getCollection(collectionName);
  if (collection != null) {
    BookToDb().setBookCollection(bookId, collection.id);
  } else {
    int id = await BookToDb().addCollection(collectionName);
    BookToDb().setBookCollection(bookId, id);
  }
}
