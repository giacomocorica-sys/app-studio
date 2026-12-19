// File system "finto" per la versione web di Folio: tutto in memoria, salvato in IndexedDB.
// Implementa solo la parte di dart:io che Folio usa.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart' show GZipEncoder, GZipDecoder;
import 'package:idb_shim/idb_browser.dart';

String _norm(String p) {
  var s = p.replaceAll('\\', '/');
  while (s.contains('//')) {
    s = s.replaceAll('//', '/');
  }
  final parts = <String>[];
  for (final x in s.split('/')) {
    if (x.isEmpty || x == '.') continue;
    if (x == '..') {
      if (parts.isNotEmpty) parts.removeLast();
      continue;
    }
    parts.add(x);
  }
  return '/${parts.join('/')}';
}

String _parentOf(String p) {
  final n = _norm(p);
  final i = n.lastIndexOf('/');
  return i <= 0 ? '/' : n.substring(0, i);
}

class WebFs {
  /// File salvati sul dispositivo (IndexedDB).
  static final Map<String, Uint8List> files = {};

  /// File che stanno solo su Google Drive: percorso → {id, n: dimensione}.
  static final Map<String, Map<String, dynamic>> remote = {};

  /// Copie temporanee in memoria dei file su Drive (si perdono chiudendo l'app).
  static final Map<String, Uint8List> mem = {};
  static final Map<String, int> _memUse = {};
  static const _memBudget = 250 * 1024 * 1024;

  /// Scarica un file da Drive dato il suo id (impostato dalla sincronizzazione).
  static Future<Uint8List?> Function(String id)? fetcher;

  /// Solo cloud: i file grandi già su Drive non restano nella memoria dell'iPhone.
  static bool cloudOnly = true;

  static bool has(String p) => files.containsKey(p) || remote.containsKey(p);
  static Uint8List? bytesOf(String p) {
    final b = files[p] ?? mem[p];
    if (b != null && mem.containsKey(p)) _memUse[p] = DateTime.now().millisecondsSinceEpoch;
    return b;
  }

  /// File che conviene tenere solo su Drive (non i dati del quaderno né le copertine).
  static bool evictable(String p, int size) {
    final n = p.split('/').last.toLowerCase();
    if (n.endsWith('.json') || n == 'thumb.png' || n.endsWith('.ocr')) return false;
    return size >= 64 * 1024;
  }

  /// Il file è stato caricato su Drive: lo tolgo dalla memoria del telefono.
  static void markRemote(String p, String id) {
    p = _norm(p);
    final b = files[p];
    if (!cloudOnly || b == null || !evictable(p, b.length)) return;
    remote[p] = {'id': id, 'n': b.length};
    files.remove(p);
    mem[p] = b; // resta in memoria finché serve
    _memUse[p] = DateTime.now().millisecondsSinceEpoch;
    _dropFromDb(p);
    _saveMeta();
  }

  /// Registra un file di un altro dispositivo senza scaricarlo.
  static void addRemote(String p, String id, int size) {
    p = _norm(p);
    if (files.containsKey(p)) return;
    remote[p] = {'id': id, 'n': size};
    var q = _parentOf(p);
    while (true) {
      dirs.add(q);
      if (q == '/') break;
      q = _parentOf(q);
    }
    _saveMeta();
  }

  /// Porta in memoria un file che sta su Drive. false se non si può (rete o accesso).
  static Future<bool> fetch(String p) async {
    p = _norm(p);
    if (files.containsKey(p) || mem.containsKey(p)) return true;
    final r = remote[p];
    final f = fetcher;
    if (r == null || f == null) return false;
    final b = await f('${r['id']}');
    if (b == null) return false;
    mem[p] = b;
    _memUse[p] = DateTime.now().millisecondsSinceEpoch;
    _trimMem();
    return true;
  }

  /// Scarica in memoria tutti i file di una cartella (un quaderno) che stanno su Drive.
  static Future<int> fetchDir(String dir) async {
    final pre = '${_norm(dir)}/';
    var missing = 0;
    final need = remote.keys.where((k) => k.startsWith(pre) && !mem.containsKey(k)).toList();
    await Future.wait(need.map((k) async {
      if (!await fetch(k)) missing++;
    }));
    for (final k in mem.keys.where((k) => k.startsWith(pre))) {
      _memUse[k] = DateTime.now().millisecondsSinceEpoch;
    }
    return missing;
  }

  static void _trimMem() {
    var tot = mem.values.fold<int>(0, (a, b) => a + b.length);
    if (tot <= _memBudget) return;
    final keys = mem.keys.toList()..sort((a, b) => (_memUse[a] ?? 0).compareTo(_memUse[b] ?? 0));
    for (final k in keys) {
      if (tot <= _memBudget * 0.7) break;
      tot -= mem[k]!.length;
      mem.remove(k);
      _memUse.remove(k);
    }
  }

  static void _dropFromDb(String p) {
    final db = _db;
    if (db == null) return;
    () async {
      try {
        final tx = db.transaction(_store, idbModeReadWrite);
        await tx.objectStore(_store).delete(p);
        await tx.completed;
      } catch (_) {}
    }();
  }

  static final Map<String, int> mtime = {};
  static final Set<String> dirs = {'/'};
  static Database? _db;
  static const _store = 'files';
  static const _meta = 'meta';

  static Future<void> init() async {
    try {
      final f = getIdbFactory();
      if (f == null) return;
      _db = await f.open('folio_fs', version: 1, onUpgradeNeeded: (e) {
        final db = e.database;
        if (!db.objectStoreNames.contains(_store)) db.createObjectStore(_store);
        if (!db.objectStoreNames.contains(_meta)) db.createObjectStore(_meta);
      });
      final tx = _db!.transaction([_store, _meta], idbModeReadOnly);
      final st = tx.objectStore(_store);
      await for (final c in st.openCursor(autoAdvance: true)) {
        final v = c.value;
        files[c.key as String] = v is Uint8List ? v : Uint8List.fromList(List<int>.from(v as List));
      }
      final m = tx.objectStore(_meta);
      final d = await m.getObject('dirs');
      if (d is List) dirs.addAll(d.cast<String>());
      final r = await m.getObject('remote');
      if (r is Map) r.forEach((k, v) => remote['$k'] = Map<String, dynamic>.from(v as Map));
      final t = await m.getObject('mtime');
      if (t is Map) t.forEach((k, v) => mtime['$k'] = (v as num).toInt());
      await tx.completed;
      for (final p in [...files.keys, ...remote.keys]) {
        var q = _parentOf(p);
        while (q != '/') {
          dirs.add(q);
          q = _parentOf(q);
        }
      }
    } catch (_) {}
  }

  static Timer? _metaT;
  static void _saveMeta() {
    _metaT?.cancel();
    _metaT = Timer(const Duration(milliseconds: 400), () async {
      final db = _db;
      if (db == null) return;
      try {
        final tx = db.transaction(_meta, idbModeReadWrite);
        final m = tx.objectStore(_meta);
        await m.put(dirs.toList(), 'dirs');
        await m.put(Map<String, int>.from(mtime), 'mtime');
        await m.put({for (final e in remote.entries) e.key: Map<String, dynamic>.from(e.value)}, 'remote');
        await tx.completed;
      } catch (_) {}
    });
  }

  static void put(String p, Uint8List b) {
    p = _norm(p);
    files[p] = b;
    remote.remove(p);
    mem.remove(p);
    mtime[p] = DateTime.now().millisecondsSinceEpoch;
    var q = _parentOf(p);
    while (true) {
      dirs.add(q);
      if (q == '/') break;
      q = _parentOf(q);
    }
    final db = _db;
    if (db != null) {
      () async {
        try {
          final tx = db.transaction(_store, idbModeReadWrite);
          await tx.objectStore(_store).put(b, p);
          await tx.completed;
        } catch (_) {}
      }();
    }
    _saveMeta();
  }

  static void remove(String p) {
    p = _norm(p);
    files.remove(p);
    remote.remove(p);
    mem.remove(p);
    mtime.remove(p);
    final db = _db;
    if (db != null) {
      () async {
        try {
          final tx = db.transaction(_store, idbModeReadWrite);
          await tx.objectStore(_store).delete(p);
          await tx.completed;
        } catch (_) {}
      }();
    }
    _saveMeta();
  }
}

class FileSystemException implements Exception {
  final String message;
  final String? path;
  const FileSystemException([this.message = '', this.path]);
  @override
  String toString() => 'FileSystemException: $message${path == null ? '' : ', path = $path'}';
}

class PathNotFoundException extends FileSystemException {
  const PathNotFoundException(String path) : super('Not found', path);
}

enum FileMode { read, write, append, writeOnly, writeOnlyAppend }

enum FileSystemEntityType { file, directory, link, notFound }

class FileStat {
  final DateTime modified;
  final DateTime changed;
  final DateTime accessed;
  final int size;
  final FileSystemEntityType type;
  FileStat._(this.modified, this.size, this.type)
      : changed = modified,
        accessed = modified;
}

abstract class FileSystemEntity {
  String get path;
  Uri get uri => Uri.file(path);
  Directory get parent => Directory(_parentOf(path));
  bool get isAbsolute => path.startsWith('/');
  Future<bool> exists();
  bool existsSync();
  Future<FileSystemEntity> delete({bool recursive = false});
  void deleteSync({bool recursive = false});
  Future<FileSystemEntity> rename(String newPath);
  FileSystemEntity renameSync(String newPath);
  Future<FileStat> stat() async => statSync();
  FileStat statSync();

  static Future<bool> isDirectory(String p) async => WebFs.dirs.contains(_norm(p));
  static bool isDirectorySync(String p) => WebFs.dirs.contains(_norm(p));
  static Future<bool> isFile(String p) async => WebFs.has(_norm(p));
  static bool isFileSync(String p) => WebFs.has(_norm(p));
  static Future<FileSystemEntityType> type(String p, {bool followLinks = true}) async => typeSync(p);
  static FileSystemEntityType typeSync(String p, {bool followLinks = true}) {
    final n = _norm(p);
    if (WebFs.has(n)) return FileSystemEntityType.file;
    if (WebFs.dirs.contains(n)) return FileSystemEntityType.directory;
    return FileSystemEntityType.notFound;
  }
}

class File extends FileSystemEntity {
  @override
  final String path;
  File(String p) : path = _norm(p);
  factory File.fromUri(Uri u) => File(u.path);

  String get _p => path;
  @override
  File get absolute => this;

  Uint8List _bytes() {
    final b = WebFs.bytesOf(_p);
    if (b == null) {
      if (WebFs.remote.containsKey(_p)) throw FileSystemException('Il file è su Google Drive e non è ancora stato scaricato', _p);
      throw PathNotFoundException(_p);
    }
    return b;
  }

  @override
  Future<bool> exists() async => WebFs.has(_p);
  @override
  bool existsSync() => WebFs.has(_p);
  Future<File> create({bool recursive = false, bool exclusive = false}) async {
    createSync(recursive: recursive);
    return this;
  }

  void createSync({bool recursive = false, bool exclusive = false}) {
    if (!WebFs.has(_p)) WebFs.put(_p, Uint8List(0));
  }

  // copia: PDF.js e altri trasferiscono il buffer a un worker e lo "staccano"
  Future<Uint8List> readAsBytes() async {
    await WebFs.fetch(_p);
    return Uint8List.fromList(_bytes());
  }
  Uint8List readAsBytesSync() => Uint8List.fromList(_bytes());
  Future<String> readAsString({Encoding encoding = utf8}) async {
    await WebFs.fetch(_p);
    return readAsStringSync(encoding: encoding);
  }
  String readAsStringSync({Encoding encoding = utf8}) => encoding.decode(_bytes());
  Future<List<String>> readAsLines({Encoding encoding = utf8}) async => const LineSplitter().convert(readAsStringSync(encoding: encoding));
  List<String> readAsLinesSync({Encoding encoding = utf8}) => const LineSplitter().convert(readAsStringSync(encoding: encoding));

  Future<File> writeAsBytes(List<int> bytes, {FileMode mode = FileMode.write, bool flush = false}) async {
    writeAsBytesSync(bytes, mode: mode, flush: flush);
    return this;
  }

  void writeAsBytesSync(List<int> bytes, {FileMode mode = FileMode.write, bool flush = false}) {
    final append = mode == FileMode.append || mode == FileMode.writeOnlyAppend;
    if (append && WebFs.bytesOf(_p) != null) {
      final old = WebFs.bytesOf(_p)!;
      final b = Uint8List(old.length + bytes.length)
        ..setAll(0, old)
        ..setAll(old.length, bytes);
      WebFs.put(_p, b);
    } else {
      WebFs.put(_p, bytes is Uint8List ? Uint8List.fromList(bytes) : Uint8List.fromList(bytes));
    }
  }

  Future<File> writeAsString(String s, {FileMode mode = FileMode.write, Encoding encoding = utf8, bool flush = false}) =>
      writeAsBytes(encoding.encode(s), mode: mode, flush: flush);
  void writeAsStringSync(String s, {FileMode mode = FileMode.write, Encoding encoding = utf8, bool flush = false}) =>
      writeAsBytesSync(encoding.encode(s), mode: mode, flush: flush);

  Future<int> length() async => lengthSync();
  int lengthSync() => WebFs.bytesOf(_p)?.length ?? ((WebFs.remote[_p]?['n'] as num?)?.toInt() ?? _bytes().length);
  Future<DateTime> lastModified() async => lastModifiedSync();
  DateTime lastModifiedSync() => DateTime.fromMillisecondsSinceEpoch(WebFs.mtime[_p] ?? 0);
  Future<void> setLastModified(DateTime t) async => WebFs.mtime[_p] = t.millisecondsSinceEpoch;

  Future<File> copy(String newPath) async {
    await WebFs.fetch(_p);
    return copySync(newPath);
  }
  File copySync(String newPath) {
    final f = File(newPath);
    WebFs.put(f.path, Uint8List.fromList(_bytes()));
    return f;
  }

  @override
  Future<File> rename(String newPath) async => renameSync(newPath);
  @override
  File renameSync(String newPath) {
    final r = WebFs.remote[_p];
    if (r != null && !WebFs.files.containsKey(_p)) {
      final f = File(newPath);
      final m = WebFs.mem[_p];
      WebFs.remove(_p);
      WebFs.addRemote(f.path, '${r['id']}', (r['n'] as num).toInt());
      if (m != null) WebFs.mem[f.path] = m;
      return f;
    }
    final b = _bytes();
    final f = File(newPath);
    WebFs.put(f.path, b);
    WebFs.remove(_p);
    return f;
  }

  @override
  Future<File> delete({bool recursive = false}) async {
    deleteSync();
    return this;
  }

  @override
  void deleteSync({bool recursive = false}) {
    if (!WebFs.has(_p)) throw PathNotFoundException(_p);
    WebFs.remove(_p);
  }

  @override
  FileStat statSync() => WebFs.has(_p)
      ? FileStat._(lastModifiedSync(), lengthSync(), FileSystemEntityType.file)
      : FileStat._(DateTime(0), -1, FileSystemEntityType.notFound);

  Stream<List<int>> openRead([int? start, int? end]) async* {
    await WebFs.fetch(_p);
    final b = _bytes();
    yield b.sublist(start ?? 0, end ?? b.length);
  }

  IOSink openWrite({FileMode mode = FileMode.write, Encoding encoding = utf8}) => IOSink._(this, mode, encoding);

  @override
  String toString() => "File: '$path'";
}

class IOSink implements StreamSink<List<int>>, StringSink {
  final File _f;
  final Encoding encoding;
  final BytesBuilder _b = BytesBuilder(copy: false);
  final Completer<void> _done = Completer<void>();
  IOSink._(this._f, FileMode mode, this.encoding) {
    if ((mode == FileMode.append || mode == FileMode.writeOnlyAppend) && _f.existsSync()) _b.add(_f.readAsBytesSync());
  }
  @override
  void add(List<int> data) => _b.add(data);
  @override
  void addError(Object error, [StackTrace? stackTrace]) {}
  @override
  Future addStream(Stream<List<int>> stream) async {
    await for (final c in stream) {
      _b.add(c);
    }
  }

  @override
  void write(Object? obj) => _b.add(encoding.encode('$obj'));
  @override
  void writeln([Object? obj = '']) => _b.add(encoding.encode('$obj\n'));
  @override
  void writeAll(Iterable objects, [String separator = '']) => write(objects.join(separator));
  @override
  void writeCharCode(int charCode) => write(String.fromCharCode(charCode));
  Future flush() async {}
  @override
  Future close() async {
    _f.writeAsBytesSync(_b.takeBytes());
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future get done => _done.future;
}

class Directory extends FileSystemEntity {
  @override
  final String path;
  Directory(String p) : path = _norm(p);
  factory Directory.fromUri(Uri u) => Directory(u.path);
  static Directory get systemTemp => Directory('/tmp');
  static Directory get current => Directory('/');
  @override
  Directory get absolute => this;

  @override
  Future<bool> exists() async => existsSync();
  @override
  bool existsSync() => WebFs.dirs.contains(path);
  Future<Directory> create({bool recursive = false}) async {
    createSync(recursive: recursive);
    return this;
  }

  void createSync({bool recursive = false}) {
    var q = path;
    while (true) {
      WebFs.dirs.add(q);
      if (q == '/') break;
      q = _parentOf(q);
    }
    WebFs._saveMeta();
  }

  Future<Directory> createTemp([String? prefix]) async => createTempSync(prefix);
  Directory createTempSync([String? prefix]) {
    final d = Directory('$path/${prefix ?? 'tmp'}${DateTime.now().microsecondsSinceEpoch}');
    d.createSync(recursive: true);
    return d;
  }

  List<FileSystemEntity> listSync({bool recursive = false, bool followLinks = true}) {
    final pre = path == '/' ? '/' : '$path/';
    final out = <FileSystemEntity>[];
    for (final d in WebFs.dirs) {
      if (d == path || !d.startsWith(pre)) continue;
      final rest = d.substring(pre.length);
      if (recursive || !rest.contains('/')) out.add(Directory(d));
    }
    for (final f in [...WebFs.files.keys, ...WebFs.remote.keys.where((k) => !WebFs.files.containsKey(k))]) {
      if (!f.startsWith(pre)) continue;
      final rest = f.substring(pre.length);
      if (recursive || !rest.contains('/')) out.add(File(f));
    }
    return out;
  }

  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) =>
      Stream.fromIterable(listSync(recursive: recursive));

  @override
  Future<Directory> delete({bool recursive = false}) async {
    deleteSync(recursive: recursive);
    return this;
  }

  @override
  void deleteSync({bool recursive = false}) {
    final pre = path == '/' ? '/' : '$path/';
    for (final f in [...WebFs.files.keys, ...WebFs.remote.keys].where((f) => f.startsWith(pre)).toList()) {
      WebFs.remove(f);
    }
    WebFs.dirs.removeWhere((d) => d == path || d.startsWith(pre));
    WebFs._saveMeta();
  }

  @override
  Future<Directory> rename(String newPath) async => renameSync(newPath);
  @override
  Directory renameSync(String newPath) {
    final to = Directory(newPath);
    final pre = '$path/';
    for (final f in WebFs.files.keys.where((f) => f.startsWith(pre)).toList()) {
      WebFs.put('${to.path}/${f.substring(pre.length)}', WebFs.files[f]!);
      WebFs.remove(f);
    }
    for (final f in WebFs.remote.keys.where((f) => f.startsWith(pre)).toList()) {
      File(f).renameSync('${to.path}/${f.substring(pre.length)}');
    }
    for (final d in WebFs.dirs.where((d) => d == path || d.startsWith(pre)).toList()) {
      WebFs.dirs.add(to.path + d.substring(path.length));
    }
    WebFs.dirs.removeWhere((d) => d == path || d.startsWith(pre));
    to.createSync(recursive: true);
    return to;
  }

  @override
  FileStat statSync() => FileStat._(DateTime.now(), 0, existsSync() ? FileSystemEntityType.directory : FileSystemEntityType.notFound);

  @override
  String toString() => "Directory: '$path'";
}

class Platform {
  static const bool isAndroid = false;
  static const bool isIOS = false;
  static const bool isWindows = false;
  static const bool isMacOS = false;
  static const bool isLinux = false;
  static const bool isFuchsia = false;
  static const String operatingSystem = 'web';
  static const String operatingSystemVersion = '';
  static const String pathSeparator = '/';
  static const String resolvedExecutable = '';
  static const String executable = '';
  static const String version = '';
  static const String localHostname = 'localhost';
  static const int numberOfProcessors = 4;
  static const Map<String, String> environment = {};
  static String get localeName => 'it_IT';
  static List<String> get executableArguments => const [];
}

class ProcessResult {
  final int pid = 0;
  final int exitCode;
  final dynamic stdout;
  final dynamic stderr;
  ProcessResult(int pid, this.exitCode, this.stdout, this.stderr);
}

enum ProcessStartMode { normal, inheritStdio, detached, detachedWithStdio }

class Process {
  bool kill([dynamic signal]) => false;
  Stream<List<int>> get stdout => const Stream<List<int>>.empty();
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();
  int get pid => 0;
  Future<int> get exitCode async => 0;
  static Future<ProcessResult> run(String executable, List<String> arguments,
          {String? workingDirectory, Map<String, String>? environment, bool includeParentEnvironment = true, bool runInShell = false, Encoding? stdoutEncoding, Encoding? stderrEncoding}) async =>
      throw UnsupportedError('Process non disponibile sul web');
  static Future<Process> start(String executable, List<String> arguments,
          {String? workingDirectory, Map<String, String>? environment, bool includeParentEnvironment = true, bool runInShell = false, ProcessStartMode mode = ProcessStartMode.normal}) async =>
      throw UnsupportedError('Process non disponibile sul web');
}

Never exit(int code) => throw UnsupportedError('exit non disponibile sul web');

class InternetAddress {
  final String address;
  InternetAddress(this.address);
  static final InternetAddress loopbackIPv4 = InternetAddress('127.0.0.1');
  static final InternetAddress anyIPv4 = InternetAddress('0.0.0.0');
}

class Socket extends Stream<Uint8List> {
  @override
  StreamSubscription<Uint8List> listen(void Function(Uint8List event)? onData, {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      const Stream<Uint8List>.empty().listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  void write(Object? o) {}
  void add(List<int> d) {}
  void destroy() {}
  Future close() async {}
  static Future<Socket> connect(dynamic host, int port, {dynamic sourceAddress, int sourcePort = 0, Duration? timeout}) async =>
      throw UnsupportedError('Socket non disponibile sul web');
}

class ServerSocket extends Stream<Socket> {
  int get port => 0;
  @override
  StreamSubscription<Socket> listen(void Function(Socket event)? onData, {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      const Stream<Socket>.empty().listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  Future<ServerSocket> close() async => this;
  static Future<ServerSocket> bind(dynamic address, int port, {int backlog = 0, bool v6Only = false, bool shared = false}) async =>
      throw UnsupportedError('ServerSocket non disponibile sul web');
}

const GZipCodec gzip = GZipCodec();

/// gzip compatibile con dart:io, fatto con il pacchetto archive (funziona nel browser).
class GZipCodec {
  const GZipCodec();
  List<int> encode(List<int> data) => GZipEncoder().encode(data) ?? const <int>[];
  List<int> decode(List<int> data) => GZipDecoder().decodeBytes(data);
}

final stdout = _Out();

class _Out {
  void write(Object? o) {}
  void writeln([Object? o]) {}
}
