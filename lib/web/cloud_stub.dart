import 'dart:typed_data';

bool get cloudActive => false;
void cloudMarkRemote(String path, String id) {}
void cloudAddRemote(String path, String id, int size) {}
bool cloudIsRemote(String path) => false;
void cloudSetFetcher(Future<Uint8List?> Function(String id) f) {}
Future<int> cloudFetchDir(String dir) async => 0;
int cloudLocalBytes() => 0;
