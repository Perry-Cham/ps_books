import 'dart:convert';
import 'dart:typed_data';

import '../models/reader_book.dart';
import '../models/reader_resource.dart';
import '../models/reader_section.dart';
import '../models/reader_toc_entry.dart';
import 'fb2_html_converter.dart' as fb2;

/// FB2 adapter: turns the converter's output into a [ReaderBook].
///
/// Every chapter document is registered under its 4-padded name
/// (`section0000.html`, …) and the FB2 default stylesheet is part of the
/// resource store, so the skeleton can link it like any book stylesheet.
class Fb2Parser {
  const Fb2Parser();

  Future<ReaderBook> parse(Uint8List bytes) async {
    final result = fb2.Fb2Parser.parse(bytes);

    final resources = <String, ReaderResource>{...result.resources};
    final sections = <ReaderSection>[];
    for (var i = 0; i < result.sections.length; i++) {
      final s = result.sections[i];
      resources[s.path] = ReaderResource(
        path: s.path,
        mimeType: 'text/html; charset=utf-8',
        bytes: Uint8List.fromList(utf8.encode(s.document)),
      );
      sections.add(ReaderSection(
        index: i,
        path: s.path,
        fragment: s.fragment,
        title: s.title,
      ));
    }

    final toc = [
      for (final t in result.toc)
        ReaderTocEntry(title: t.title, sectionIndex: t.sectionIndex),
    ];

    return ReaderBook(
      title: result.title,
      author: result.author,
      sections: sections,
      resources: resources,
      toc: toc,
      coverPath: result.coverPath,
      cssPaths: [fb2.Fb2Parser.defaultCssPath],
    );
  }
}
