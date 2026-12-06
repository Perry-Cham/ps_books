import 'dart:convert';
import 'dart:typed_data';

/// Pure-Dart, isolate-safe decoding of FB2/MOBI text payloads.
///
/// The app-wide `UniversalBookDecoder` uses `charset_converter`, which is a
/// platform channel and therefore unusable inside `compute()` isolates. This
/// decoder keeps the same detection order (BOM → structural UTF-8 check →
/// legacy code page) but implements the legacy code pages in pure Dart.
class BookTextDecoder {
  BookTextDecoder._();

  /// Decodes XML/HTML text bytes to a Dart string.
  static String decode(Uint8List bytes) {
    if (bytes.isEmpty) return '';
    // UTF-8 BOM
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return utf8.decode(bytes.sublist(3), allowMalformed: true);
    }
    // UTF-16 BOMs
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      return _decodeUtf16(bytes.sublist(2), littleEndian: true);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return _decodeUtf16(bytes.sublist(2), littleEndian: false);
    }
    if (_isLikelyUtf8(bytes)) {
      return utf8.decode(bytes, allowMalformed: true);
    }
    // XML declaration can name the code page even without a BOM.
    // latin1 never fails — every byte maps to a code point.
    final head = latin1
        .decode(bytes.sublist(0, bytes.length > 128 ? 128 : bytes.length));
    final m = RegExp("encoding\\s*=\\s*['\"]([^'\"]+)['\"]",
            caseSensitive: false)
        .firstMatch(head);
    final enc = m?.group(1)?.toLowerCase();
    if (enc != null && RegExp(r'1251').hasMatch(enc)) {
      return decodeCp1251(bytes);
    }
    // MOBI textEncoding 1252-ish (the common legacy case) or unknown.
    return decodeCp1252(bytes);
  }

  static String _decodeUtf16(Uint8List bytes, {required bool littleEndian}) {
    final units = <int>[];
    for (var i = 0; i + 1 < bytes.length; i += 2) {
      units.add(littleEndian
          ? bytes[i] | (bytes[i + 1] << 8)
          : (bytes[i] << 8) | bytes[i + 1]);
    }
    // String.fromCharCodes handles surrogate pairs correctly.
    return String.fromCharCodes(units);
  }

  static bool _isLikelyUtf8(Uint8List bytes) {
    var i = 0;
    final maxInspect = bytes.length > 4096 ? 4096 : bytes.length;
    while (i < maxInspect) {
      final byte = bytes[i];
      if ((byte & 0x80) == 0) {
        i++;
        continue;
      }
      var expected = 0;
      if ((byte & 0xE0) == 0xC0) {
        expected = 1;
      } else if ((byte & 0xF0) == 0xE0) {
        expected = 2;
      } else if ((byte & 0xF8) == 0xF0) {
        expected = 3;
      } else {
        return false;
      }
      i++;
      for (var j = 0; j < expected; j++) {
        if (i >= maxInspect) return true;
        if ((bytes[i] & 0xC0) != 0x80) return false;
        i++;
      }
    }
    return true;
  }

  /// Windows-1252 (superset of latin1 in 0x80–0x9F — the smart quotes,
  /// dashes and ellipses legacy MOBI books actually use).
  static String decodeCp1252(List<int> bytes) {
    final out = StringBuffer(bytes.length);
    for (final b in bytes) {
      if (b < 0x80) {
        out.writeCharCode(b);
      } else {
        out.writeCharCode(_cp1252High[b - 0x80]);
      }
    }
    return out.toString();
  }

  /// Windows-1251 — the legacy code page most non-UTF-8 FB2 files use.
  static String decodeCp1251(List<int> bytes) {
    final out = StringBuffer(bytes.length);
    for (final b in bytes) {
      if (b < 0x80) {
        out.writeCharCode(b);
      } else {
        out.writeCharCode(_cp1251High[b - 0x80]);
      }
    }
    return out.toString();
  }
}

const List<int> _cp1252High = [
  0x20AC, 0x81, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, //
  0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x8D, 0x017D, 0x8F,
  0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
  0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x9D, 0x017E, 0x0178,
];

/// High half (0x80–0xFF) of Windows-1251.
const List<int> _cp1251High = [
  0x0402, 0x0403, 0x201A, 0x0453, 0x201E, 0x2026, 0x2020, 0x2021,
  0x20AC, 0x2030, 0x0409, 0x2039, 0x040A, 0x040C, 0x040B, 0x040F,
  0x0452, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
  0x0098, 0x2122, 0x0459, 0x203A, 0x045A, 0x045C, 0x045B, 0x045F,
  0x00A0, 0x040E, 0x045E, 0x0408, 0x00A4, 0x0490, 0x00A6, 0x00A7,
  0x0401, 0x00A9, 0x0404, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x0407,
  0x00B0, 0x00B1, 0x0406, 0x0456, 0x0491, 0x00B5, 0x00B6, 0x00B7,
  0x0451, 0x2116, 0x0454, 0x00BB, 0x0458, 0x0405, 0x0455, 0x0457,
  0x0410, 0x0411, 0x0412, 0x0413, 0x0414, 0x0415, 0x0416, 0x0417,
  0x0418, 0x0419, 0x041A, 0x041B, 0x041C, 0x041D, 0x041E, 0x041F,
  0x0420, 0x0421, 0x0422, 0x0423, 0x0424, 0x0425, 0x0426, 0x0427,
  0x0428, 0x0429, 0x042A, 0x042B, 0x042C, 0x042D, 0x042E, 0x042F,
  0x0430, 0x0431, 0x0432, 0x0433, 0x0434, 0x0435, 0x0436, 0x0437,
  0x0438, 0x0439, 0x043A, 0x043B, 0x043C, 0x043D, 0x043E, 0x043F,
  0x0440, 0x0441, 0x0442, 0x0443, 0x0444, 0x0445, 0x0446, 0x0447,
  0x0448, 0x0449, 0x044A, 0x044B, 0x044C, 0x044D, 0x044E, 0x044F,
];
