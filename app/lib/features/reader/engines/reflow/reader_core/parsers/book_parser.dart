import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;

import '../models/book_type.dart';
import '../models/reader_book.dart';
import '../models/reader_resource.dart';
import 'default_styles.dart';
import 'epub_parser.dart';
import 'fb2_parser.dart';
import 'mobi_parser.dart';

/// Entry point of the parser layer: picks the per-format parser and runs it
/// on an isolate, returning the normalized [ReaderBook].
class BookParser {
  BookParser._();

  /// Parses [bytes] as [type]. Heavy work (decompression, XML/HTML
  /// normalization) happens off the UI thread.
  static Future<ReaderBook> parse(Uint8List bytes, BookType type) async {
    final book = await switch (type) {
      BookType.mobi => compute(_parseMobi, bytes),
      BookType.epub => compute(_parseEpub, bytes),
      BookType.fb2 => compute(_parseFb2, bytes),
    };
    return book;
  }

  static Future<ReaderBook> _parseMobi(Uint8List bytes) =>
      const MobiParser().parse(bytes);

  static Future<ReaderBook> _parseEpub(Uint8List bytes) =>
      const EpubParser().parse(bytes);

  static Future<ReaderBook> _parseFb2(Uint8List bytes) =>
      const Fb2Parser().parse(bytes);

  /// Registers the engine-level base stylesheet on a parsed book.
  ///
  /// Called by the server on mount — the resource store must contain every
  /// path the skeleton links.
  static ReaderBook withBaseStylesheet(ReaderBook book) {
    final path = 'styles/reader-base.css';
    final resources = Map<String, ReaderResource>.of(book.resources);
    resources[path] ??= ReaderResource(
      path: path,
      mimeType: 'text/css; charset=utf-8',
      bytes: Uint8List.fromList(utf8.encode(readerBaseCss)),
    );
    final cssPaths = book.cssPaths.contains(path)
        ? book.cssPaths
        : [path, ...book.cssPaths];
    return ReaderBook(
      title: book.title,
      author: book.author,
      sections: book.sections,
      resources: resources,
      toc: book.toc,
      coverPath: book.coverPath,
      cssPaths: cssPaths,
    );
  }
}
