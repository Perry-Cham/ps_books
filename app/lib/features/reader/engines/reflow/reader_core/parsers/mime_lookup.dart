/// Minimal MIME lookup for serving book resources.
String mimeForPath(String path) {
  final p = path.toLowerCase();
  String ext(String def) {
    final i = p.lastIndexOf('.');
    return i < 0 ? def : p.substring(i + 1);
  }

  switch (ext('')) {
    case 'html':
    case 'xhtml':
    case 'htm':
      return 'text/html; charset=utf-8';
    case 'css':
      return 'text/css; charset=utf-8';
    case 'js':
      return 'application/javascript';
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'png':
      return 'image/png';
    case 'gif':
      return 'image/gif';
    case 'svg':
      return 'image/svg+xml';
    case 'bmp':
      return 'image/bmp';
    case 'webp':
      return 'image/webp';
    case 'ttf':
      return 'font/ttf';
    case 'otf':
      return 'font/otf';
    case 'ttc':
      return 'font/collection';
    case 'woff':
      return 'font/woff';
    case 'woff2':
      return 'font/woff2';
    case 'json':
      return 'application/json';
    case 'txt':
      return 'text/plain; charset=utf-8';
    default:
      return 'application/octet-stream';
  }
}
