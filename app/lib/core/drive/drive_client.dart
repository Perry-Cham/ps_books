// core/drive/drive_client.dart
//
// Shared Google Drive client plumbing. The authenticated Drive client is
// produced by the Google auth service (see core/auth/google); these helpers
// are used by features that sync against the app's "P's Books" Drive folder
// (library drive-book sync, wishlist downloads, etc.).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:googleapis/drive/v3.dart' as drive;

import 'package:ps_books/core/auth/google/abstract.dart';
import 'package:ps_books/core/auth/google/google_auth.dart';

/// Returns an authenticated Google Drive client for [authService], or
/// `null` when the user is not signed in.
Future<drive.DriveApi?> getDriveClient(AuthService authService) =>
    authService.getDriveApi();

final driveBooksProvider = FutureProvider<List<drive.File>>((ref) async {
  final authService = ref.watch(authServiceProvider);

  // 1. Get the Drive API instance
  final driveApi = await authService.getDriveApi();
  if (driveApi == null) {
    throw Exception('Failed to authenticate with Google Drive');
  }

  // 2. Get the Folder ID (This method already handles creation if missing)
  final folderId = await authService.folderId;
  if (folderId == null) {
    throw Exception('Could not locate or create app folder');
  }

  // 3. Fetch the metadata for files inside that folder
  final String query = "'$folderId' in parents and trashed = false";
  final  fileList = await driveApi.files.list(
    q: query,
    $fields: "files(id, name, mimeType, size, modifiedTime, thumbnailLink)",
  );

  return fileList.files ?? [];
});
