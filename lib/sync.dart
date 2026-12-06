import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:extension_google_sign_in_as_googleapis_auth/extension_google_sign_in_as_googleapis_auth.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:googleapis_auth/auth_io.dart' as gauth;
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'package:path_provider/path_provider.dart';

import 'models.dart';
import 'storage.dart';

/// Configurazione del progetto Firebase "App Studio" (piano gratuito Spark).
class FirebaseConfig {
  static const projectId = 'app-studio-197e8';
  static const appId = '1:679838679144:android:f2365f4fb8fb475a703bdd';
  static const webAppId = '1:679838679144:web:89ec2c4721d4e93a703bdd';
  static const senderId = '679838679144';
  static const apiKey = 'AIzaSyC9IsB_OEW_UK4aZUSbMYrJzfF9jFYEN5M';
  static const webClientId =
      '679838679144-c28ug3eos605robjlfjatb9uu4bug3p8.apps.googleusercontent.com';
  // Client OAuth "applicazione desktop" per Windows (non riservato per definizione).
  static const desktopClientId =
      '679838679144-t6sqishg5m5cq18gl7eopgqcav33bgi2.apps.googleusercontent.com';
  static const desktopSecret = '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';
  static bool get configured => apiKey.isNotEmpty && webClientId.isNotEmpty;
}

/// Sincronizzazione locale-prima: tutto si salva sul dispositivo e funziona
/// offline; quando c'è rete le modifiche partono subito verso Firebase
/// (annotazioni) e Google Drive (PDF, foto, audio, video), e quelle
/// dell'altro dispositivo arrivano in tempo reale.
class SyncService extends ChangeNotifier {
  SyncService._();
  static final SyncService instance = SyncService._();

  final GoogleSignIn _google = GoogleSignIn(
    scopes: const ['email', drive.DriveApi.driveFileScope],
    serverClientId: FirebaseConfig.webClientId.isEmpty ? null : FirebaseConfig.webClientId,
  );

  bool ready = false;
  bool busy = false;
  String status = 'Non attiva';
  String? email;
  String? _uid;
  String _device = '';
  drive.DriveApi? _drive;
  String? _driveFolder;

  StreamSubscription? _nbSub;
  StreamSubscription? _folderSub;
  final Map<String, Timer> _pending = {};
  final Map<String, String> _pushedHash = {}; // pageKey -> hash
  Map<String, dynamic> _state = {};

  /// Pagine aggiornate da un altro dispositivo (notebookId).
  final StreamController<String> remoteChanges = StreamController.broadcast();

  bool get signedIn => _uid != null;

  FirebaseFirestore get _db => FirebaseFirestore.instance;
  DocumentReference<Map<String, dynamic>> get _user => _db.collection('users').doc(_uid);

  // ---------------------------------------------------------------------------
  // Avvio e accesso

  Future<void> init() async {
    if (!(Platform.isAndroid || Platform.isWindows)) {
      status = 'Sincronizzazione non disponibile su questo sistema';
      return;
    }
    if (!FirebaseConfig.configured) {
      status = 'Sincronizzazione non configurata';
      return;
    }
    try {
      await Firebase.initializeApp(
        options: FirebaseOptions(
          apiKey: FirebaseConfig.apiKey,
          appId: Platform.isWindows ? FirebaseConfig.webAppId : FirebaseConfig.appId,
          messagingSenderId: FirebaseConfig.senderId,
          projectId: FirebaseConfig.projectId,
          storageBucket: '${FirebaseConfig.projectId}.firebasestorage.app',
        ),
      );
      _db.settings = const Settings(persistenceEnabled: true, cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED);
      await _loadState();
      ready = true;
      if (Platform.isWindows) {
        final saved = _state['desktopCreds'];
        if (saved is Map && FirebaseAuth.instance.currentUser != null) {
          final creds = _credsFromJson(Map<String, dynamic>.from(saved));
          final client = gauth.autoRefreshingClient(
              gauth.ClientId(FirebaseConfig.desktopClientId, FirebaseConfig.desktopSecret),
              creds,
              http.Client());
          await _startCommon(FirebaseAuth.instance.currentUser!.email, client);
        } else {
          status = 'Accedi per sincronizzare';
        }
      } else {
        final acc = await _google.signInSilently();
        if (acc != null && FirebaseAuth.instance.currentUser != null) {
          await _start(acc);
        } else {
          status = 'Accedi per sincronizzare';
        }
      }
    } catch (e) {
      status = 'Errore di avvio: $e';
    }
    notifyListeners();
  }

  Future<void> signIn() async {
    if (!ready) return;
    try {
      busy = true;
      status = 'Accesso in corso…';
      notifyListeners();
      if (Platform.isWindows) {
        final client = await gauth.clientViaUserConsent(
          gauth.ClientId(FirebaseConfig.desktopClientId, FirebaseConfig.desktopSecret),
          ['openid', 'email', drive.DriveApi.driveFileScope],
          (url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
        );
        final c = client.credentials;
        await FirebaseAuth.instance.signInWithCredential(
          GoogleAuthProvider.credential(idToken: c.idToken, accessToken: c.accessToken.data),
        );
        _state['desktopCreds'] = _credsToJson(c);
        await _saveState();
        client.credentialUpdates.listen((n) {
          _state['desktopCreds'] = _credsToJson(n);
          _saveState();
        });
        await _startCommon(FirebaseAuth.instance.currentUser?.email, client);
        await syncAll();
        return;
      }
      final acc = await _google.signIn();
      if (acc == null) {
        status = 'Accesso annullato';
        return;
      }
      final auth = await acc.authentication;
      await FirebaseAuth.instance.signInWithCredential(
        GoogleAuthProvider.credential(idToken: auth.idToken, accessToken: auth.accessToken),
      );
      await _start(acc);
      await syncAll();
    } catch (e) {
      status = 'Accesso non riuscito: $e';
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> signOut() async {
    await _nbSub?.cancel();
    await _folderSub?.cancel();
    await FirebaseAuth.instance.signOut();
    if (Platform.isWindows) {
      _state.remove('desktopCreds');
      await _saveState();
    } else {
      await _google.signOut();
    }
    _uid = null;
    email = null;
    _drive = null;
    status = 'Disconnesso';
    notifyListeners();
  }

  Future<void> _start(GoogleSignInAccount acc) async {
    await _startCommon(acc.email, await _google.authenticatedClient());
  }

  static Map<String, dynamic> _credsToJson(gauth.AccessCredentials c) => {
        'type': c.accessToken.type,
        'data': c.accessToken.data,
        'expiry': c.accessToken.expiry.toIso8601String(),
        'refresh': c.refreshToken,
        'id': c.idToken,
        'scopes': c.scopes,
      };

  static gauth.AccessCredentials _credsFromJson(Map<String, dynamic> j) => gauth.AccessCredentials(
        gauth.AccessToken(j['type'] as String, j['data'] as String, DateTime.parse(j['expiry'] as String).toUtc()),
        j['refresh'] as String?,
        ((j['scopes'] as List?) ?? []).cast<String>(),
        idToken: j['id'] as String?,
      );

  Future<void> _startCommon(String? mail, http.Client? client) async {
    _uid = FirebaseAuth.instance.currentUser!.uid;
    email = mail;
    if (client != null) _drive = drive.DriveApi(client);
    _device = (_state['device'] as String?) ?? newId();
    _state['device'] = _device;
    await _saveState();
    _listen();
    status = 'Sincronizzata';
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Stato locale della sincronizzazione

  Future<File> _stateFile() async =>
      File('${(await getApplicationDocumentsDirectory()).path}/sync_state.json');

  Future<void> _loadState() async {
    try {
      final f = await _stateFile();
      if (await f.exists()) _state = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      final h = _state['hash'];
      if (h is Map) _pushedHash.addAll(h.map((k, v) => MapEntry('$k', '$v')));
    } catch (_) {}
  }

  Future<void> _saveState() async {
    _state['hash'] = _pushedHash;
    final f = await _stateFile();
    await f.writeAsString(jsonEncode(_state));
  }

  Map<String, dynamic> get _driveIds =>
      (_state['drive'] as Map<String, dynamic>?) ?? (_state['drive'] = <String, dynamic>{});

  // ---------------------------------------------------------------------------
  // Invio delle modifiche locali

  /// Chiamato da Storage a ogni salvataggio: invio dopo una breve pausa.
  void onLocalSave(Notebook nb) {
    if (!signedIn) return;
    _pending[nb.id]?.cancel();
    _pending[nb.id] = Timer(const Duration(milliseconds: 700), () => _push(nb.id));
  }

  void onLocalDelete(String id) {
    if (!signedIn) return;
    _user.collection('notebooks').doc(id).set(
        {'deleted': true, 'updated': DateTime.now().millisecondsSinceEpoch, 'device': _device},
        SetOptions(merge: true));
  }

  void onFolders(List<FolderInfo> folders) {
    if (!signedIn) return;
    _user.collection('meta').doc('folders').set({
      'list': folders.map((f) => f.toJson()).toList(),
      'device': _device,
      'updated': DateTime.now().millisecondsSinceEpoch,
    });
  }

  Future<void> _push(String id) async {
    try {
      final nb = await Storage.instance.load(id);
      final ref = _user.collection('notebooks').doc(id);
      final batch = _db.batch();
      var changed = false;
      if (nb.isDoc) {
        final content = jsonEncode(await Storage.instance.loadDoc(id));
        final h = md5.convert(utf8.encode(content)).toString();
        final key = '$id/_doc';
        if (_pushedHash[key] != h) {
          _pushedHash[key] = h;
          changed = true;
          final packed = base64Encode(gzip.encode(utf8.encode(content)));
          const chunk = 700000;
          final n = (packed.length / chunk).ceil().clamp(1, 1000);
          final pref = ref.collection('pages').doc('_doc');
          for (var k = 0; k < n; k++) {
            batch.set(pref.collection('c').doc('$k'), {
              'd': packed.substring(k * chunk, ((k + 1) * chunk).clamp(0, packed.length)),
            });
          }
          batch.set(pref, {'h': h, 'n': n, 'device': _device, 'updated': DateTime.now().millisecondsSinceEpoch});
        }
      }
      for (final p in nb.pages) {
        final content = jsonEncode({
          's': p.strokes.map((s) => s.toJson()).toList(),
          'it': p.items.map((i) => i.toJson()).toList(),
        });
        final h = md5.convert(utf8.encode(content)).toString();
        final key = '$id/${p.id}';
        if (_pushedHash[key] == h) continue;
        _pushedHash[key] = h;
        changed = true;
        final packed = base64Encode(gzip.encode(utf8.encode(content)));
        const chunk = 700000;
        final n = (packed.length / chunk).ceil().clamp(1, 1000);
        final pref = ref.collection('pages').doc(p.id);
        for (var k = 0; k < n; k++) {
          batch.set(pref.collection('c').doc('$k'), {
            'd': packed.substring(k * chunk, ((k + 1) * chunk).clamp(0, packed.length)),
          });
        }
        batch.set(pref, {'h': h, 'n': n, 'device': _device, 'updated': DateTime.now().millisecondsSinceEpoch});
      }
      final meta = nb.toJson()..remove('pages');
      meta['order'] = [
        for (final p in nb.pages)
          (p.toJson()
            ..remove('s')
            ..remove('it'))
      ];
      meta['device'] = _device;
      meta['deleted'] = false;
      batch.set(ref, meta);
      await batch.commit();
      await _saveState();
      if (changed) status = 'Sincronizzata';
      notifyListeners();
      unawaited(_uploadFiles(nb));
    } catch (e) {
      status = 'In attesa di rete';
      notifyListeners();
    }
  }

  /// Carica su Drive i file del quaderno che non ci sono ancora.
  Future<void> _uploadFiles(Notebook nb) async {
    final api = _drive;
    if (api == null) return;
    final dir = await Storage.instance.dirOf(nb.id);
    final docImages = <String>{};
    if (nb.isDoc) {
      for (final op in await Storage.instance.loadDoc(nb.id)) {
        final ins = (op as Map)['insert'];
        if (ins is Map && ins['image'] != null) docImages.add('${ins['image']}');
      }
    }
    final names = <String>{
      ...docImages,
      if (nb.isDoc) 'originale.docx',
      for (final p in nb.pages)
        if (p.isPdf) p.src,
      for (final p in nb.pages)
        for (final it in p.items)
          if (it.file.isNotEmpty) it.file,
      'thumb.png',
    };
    for (final name in names) {
      final key = '${nb.id}/$name';
      if (_driveIds.containsKey(key)) continue;
      final f = File('${dir.path}/$name');
      if (!await f.exists()) continue;
      try {
        final folder = await _folderId();
        final meta = drive.File()
          ..name = '${nb.id}__$name'
          ..parents = [folder];
        final res = await api.files.create(meta,
            uploadMedia: drive.Media(f.openRead(), await f.length()));
        _driveIds[key] = res.id;
        await _user.collection('notebooks').doc(nb.id).set({
          'files': {name.replaceAll('.', '_'): {'name': name, 'id': res.id}}
        }, SetOptions(merge: true));
        await _saveState();
      } catch (e) {
        debugPrint('Upload rimandato $name: $e');
      }
    }
  }

  Future<String> _folderId() async {
    if (_driveFolder != null) return _driveFolder!;
    final saved = _state['driveFolder'] as String?;
    if (saved != null) return _driveFolder = saved;
    final api = _drive!;
    final q = await api.files.list(
        q: "name = 'App Studio' and mimeType = 'application/vnd.google-apps.folder' and trashed = false",
        spaces: 'drive');
    String id;
    if (q.files != null && q.files!.isNotEmpty) {
      id = q.files!.first.id!;
    } else {
      final f = await api.files.create(drive.File()
        ..name = 'App Studio'
        ..mimeType = 'application/vnd.google-apps.folder');
      id = f.id!;
    }
    _state['driveFolder'] = id;
    await _saveState();
    return _driveFolder = id;
  }

  // ---------------------------------------------------------------------------
  // Ricezione in tempo reale

  void _listen() {
    _nbSub?.cancel();
    _nbSub = _user.collection('notebooks').snapshots().listen((snap) {
      for (final ch in snap.docChanges) {
        final d = ch.doc.data();
        if (d == null) continue;
        if (d['device'] == _device) continue;
        unawaited(_pull(ch.doc.id, d));
      }
    }, onError: (_) {});
    _folderSub?.cancel();
    _folderSub = _user.collection('meta').doc('folders').snapshots().listen((s) async {
      final d = s.data();
      if (d == null || d['device'] == _device) return;
      final list = ((d['list'] as List?) ?? [])
          .map((e) => FolderInfo.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      await Storage.instance.saveFolders(list, fromSync: true);
      remoteChanges.add('*');
    }, onError: (_) {});
  }

  Future<void> _pull(String id, Map<String, dynamic> d) async {
    try {
      if (d['deleted'] == true) {
        await Storage.instance.delete(id, fromSync: true);
        remoteChanges.add(id);
        return;
      }
      Notebook? local;
      try {
        local = await Storage.instance.load(id);
      } catch (_) {}
      final remoteUpdated = (d['updated'] as num?)?.toInt() ?? 0;
      if (local != null && local.updated >= remoteUpdated) return;

      final ref = _user.collection('notebooks').doc(id);
      if (d['kind'] == 'doc') {
        final pd = (await ref.collection('pages').doc('_doc').get()).data();
        final nb = Notebook.fromJson(Map<String, dynamic>.from(d)..['pages'] = <dynamic>[]);
        nb.updated = remoteUpdated;
        await (await Storage.instance.dirOf(id)).create(recursive: true);
        await _downloadFiles(id, d);
        if (pd != null && pd['h'] != _pushedHash['$id/_doc']) {
          final n = (pd['n'] as num?)?.toInt() ?? 1;
          final buf = StringBuffer();
          for (var k = 0; k < n; k++) {
            final c = await ref.collection('pages').doc('_doc').collection('c').doc('$k').get();
            buf.write(c.data()?['d'] ?? '');
          }
          final ops = jsonDecode(utf8.decode(gzip.decode(base64Decode(buf.toString())))) as List<dynamic>;
          _pushedHash['$id/_doc'] = '${pd['h']}';
          await Storage.instance.saveDoc(nb, ops, fromSync: true);
        } else {
          await Storage.instance.save(nb, fromSync: true);
        }
        await _saveState();
        remoteChanges.add(id);
        return;
      }
      final order = ((d['order'] as List?) ?? []).cast<Map>();
      final pages = <PageModel>[];
      for (final o in order) {
        final pm = PageModel.fromJson(Map<String, dynamic>.from(o));
        final key = '$id/${pm.id}';
        final pdoc = await ref.collection('pages').doc(pm.id).get();
        final pd = pdoc.data();
        final localPage = local?.pages.where((p) => p.id == pm.id).firstOrNull;
        if (pd != null && pd['h'] != _pushedHash[key]) {
          final n = (pd['n'] as num?)?.toInt() ?? 1;
          final buf = StringBuffer();
          for (var k = 0; k < n; k++) {
            final c = await ref.collection('pages').doc(pm.id).collection('c').doc('$k').get();
            buf.write(c.data()?['d'] ?? '');
          }
          final content = jsonDecode(utf8.decode(gzip.decode(base64Decode(buf.toString()))))
              as Map<String, dynamic>;
          pm.strokes = ((content['s'] as List?) ?? [])
              .map((e) => Stroke.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList();
          pm.items = ((content['it'] as List?) ?? [])
              .map((e) => PageItem.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList();
          _pushedHash[key] = '${pd['h']}';
        } else if (localPage != null) {
          pm.strokes = localPage.strokes;
          pm.items = localPage.items;
        }
        pages.add(pm);
      }
      final nb = Notebook.fromJson(Map<String, dynamic>.from(d)..['pages'] = <dynamic>[]);
      nb.pages = pages;
      nb.updated = remoteUpdated;
      await _downloadFiles(id, d);
      await Storage.instance.save(nb, fromSync: true);
      await _saveState();
      remoteChanges.add(id);
    } catch (e) {
      debugPrint('Ricezione rimandata $id: $e');
    }
  }

  Future<void> _downloadFiles(String id, Map<String, dynamic> d) async {
    final api = _drive;
    if (api == null) return;
    final dir = await Storage.instance.dirOf(id);
    if (!await dir.exists()) await dir.create(recursive: true);
    final files = (d['files'] as Map?) ?? {};
    for (final v in files.values) {
      final m = Map<String, dynamic>.from(v as Map);
      final name = m['name'] as String;
      final f = File('${dir.path}/$name');
      if (await f.exists()) continue;
      try {
        final media = await api.files.get(m['id'] as String,
            downloadOptions: drive.DownloadOptions.fullMedia) as drive.Media;
        final sink = f.openWrite();
        await media.stream.pipe(sink);
        _driveIds['$id/$name'] = m['id'];
      } catch (e) {
        debugPrint('Download rimandato $name: $e');
      }
    }
  }

  /// Invia tutti i quaderni locali (primo accesso).
  Future<void> syncAll() async {
    if (!signedIn) return;
    status = 'Sincronizzazione…';
    notifyListeners();
    final list = await Storage.instance.list();
    for (final m in list) {
      await _push(m.id);
    }
    onFolders(await Storage.instance.folders());
    status = 'Sincronizzata';
    notifyListeners();
  }
}
