import 'dart:typed_data';

void downloadInBrowser(String filename, String mimeType, Uint8List bytes) {
  throw UnsupportedError('Browser downloads are only available on web.');
}
