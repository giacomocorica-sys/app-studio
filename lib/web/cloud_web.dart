import 'dart:typed_data';

import 'io_web.dart';

bool get cloudActive => true;
void cloudMarkRemote(String path, String id) => WebFs.markRemote(path, id);
void cloudAddRemote(String path, String id, int size) => WebFs.addRemote(path, id, size);
bool cloudIsRemote(String path) => WebFs.remote.containsKey(File(path).path) && !WebFs.files.containsKey(File(path).path);
void cloudSetFetcher(Future<Uint8List?> Function(String id) f) => WebFs.fetcher = f;
Future<int> cloudFetchDir(String dir) => WebFs.fetchDir(dir);
int cloudLocalBytes() => WebFs.files.values.fold<int>(0, (a, b) => a + b.length);
