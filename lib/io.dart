// Su Android/Windows è dart:io; sul web (iPhone/Safari) un file system che salva in IndexedDB.
export 'dart:io' if (dart.library.html) 'web/io_web.dart';
