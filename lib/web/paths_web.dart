import 'io_web.dart';

Future<Directory> getApplicationDocumentsDirectory() async => Directory('/docs')..createSync(recursive: true);
Future<Directory> getApplicationSupportDirectory() async => Directory('/support')..createSync(recursive: true);
Future<Directory> getTemporaryDirectory() async => Directory('/tmp')..createSync(recursive: true);
Future<Directory> getApplicationCacheDirectory() async => Directory('/cache')..createSync(recursive: true);
Future<Directory?> getDownloadsDirectory() async => Directory('/downloads')..createSync(recursive: true);
Future<Directory?> getExternalStorageDirectory() async => null;
Future<List<Directory>?> getExternalStorageDirectories({dynamic type}) async => null;
Future<List<Directory>?> getExternalCacheDirectories() async => null;
Future<Directory> getLibraryDirectory() async => Directory('/library')..createSync(recursive: true);
