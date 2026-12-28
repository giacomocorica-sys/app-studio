import 'dart:async';
import 'dart:convert';
import 'io.dart';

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
import 'paths.dart';
import 'dart:math' as math;
import 'dart:typed_data';

import 'extras.dart' show BackupService;
import 'models.dart';
import 'layers.dart';
import 'cloud_fs.dart';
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
    clientId: kIsWeb ? FirebaseConfig.webClientId : null, // sul web non si usa, ma senza clientId il plugin va in errore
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
  String get device => _device;
  int get pendingCount => _pending.length;
  drive.DriveApi? get driveApi => _drive;
  String get displayName => FirebaseAuth.instance.currentUser?.displayName ?? 'Io';

  /// Documento usato dal telecomando delle presentazioni.
  DocumentReference<Map<String, dynamic>> remoteDoc() => _user.collection('meta').doc('remote');
  DocumentReference<Map<String, dynamic>> userMeta(String name) => _user.collection('meta').doc(name);
  CollectionReference<Map<String, dynamic>> sharedChat(String code) => _shared(code).collection('chat');

  FirebaseFirestore get _db => FirebaseFirestore.instance;
  DocumentReference<Map<String, dynamic>> get _user => _db.collection('users').doc(_uid);

  // ---------------------------------------------------------------------------
  // Avvio e accesso

  Future<void> init() async {
    if (!(kIsWeb || Platform.isAndroid || Platform.isWindows)) {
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
          appId: (kIsWeb || Platform.isWindows) ? FirebaseConfig.webAppId : FirebaseConfig.appId,
          messagingSenderId: FirebaseConfig.senderId,
          projectId: FirebaseConfig.projectId,
          authDomain: '${FirebaseConfig.projectId}.firebaseapp.com',
          storageBucket: '${FirebaseConfig.projectId}.firebasestorage.app',
        ),
      );
      _db.settings = const Settings(persistenceEnabled: true, cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED);
      await _loadState();
      ready = true;
      if (kIsWeb) {
        cloudSetFetcher(_fetchDrive);
        // iPhone: l'accesso a Firebase resta salvato; per Drive serve un token nuovo (dura un'ora).
        final u = FirebaseAuth.instance.currentUser;
        if (u != null) {
          await _startCommon(u.email, _webDriveClient());
        } else {
          status = 'Accedi per sincronizzare';
        }
      } else if (Platform.isWindows) {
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
        if (acc != null && FirebaseAuth.instance.currentUser == null) {
          // Google ricorda l'account ma Firebase no: rientro da solo con un token nuovo
          try {
            await _firebaseFromGoogle(acc);
          } catch (e) {
            debugPrint('Rientro automatico non riuscito: $e');
          }
        }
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
      if (kIsWeb) {
        final prov = GoogleAuthProvider()
          ..addScope('email')
          ..addScope(drive.DriveApi.driveFileScope)
          ..setCustomParameters({'prompt': 'select_account'});
        final cred = await FirebaseAuth.instance.signInWithPopup(prov);
        final tok = cred.credential?.accessToken;
        if (tok != null) {
          _state['webDrive'] = {'t': tok, 'exp': DateTime.now().add(const Duration(minutes: 55)).toIso8601String()};
          await _saveState();
        }
        await _startCommon(FirebaseAuth.instance.currentUser?.email, _webDriveClient());
        await syncAll();
        return;
      }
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
      await _firebaseFromGoogle(acc);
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
    await _sharesSub?.cancel();
    for (final s in _sharedSubs.values) {
      await s.cancel();
    }
    _sharedSubs.clear();
    await _folderSub?.cancel();
    await FirebaseAuth.instance.signOut();
    if (kIsWeb) {
      _state.remove('webDrive');
      await _saveState();
    } else if (Platform.isWindows) {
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

  /// Sul web l'accesso a Drive scade dopo un'ora: serve un tocco per rinnovarlo.
  bool driveExpired = false;

  /// Rinnova l'accesso a Google Drive sul web (va chiamato dal tocco di un pulsante).
  Future<bool> renewDrive() async {
    if (!kIsWeb) return _drive != null;
    try {
      final prov = GoogleAuthProvider()
        ..addScope('email')
        ..addScope(drive.DriveApi.driveFileScope);
      final mail = FirebaseAuth.instance.currentUser?.email;
      if (mail != null) prov.setCustomParameters({'login_hint': mail});
      final cred = await FirebaseAuth.instance.signInWithPopup(prov);
      final tok = cred.credential?.accessToken;
      if (tok == null) return false;
      _state['webDrive'] = {'t': tok, 'exp': DateTime.now().add(const Duration(minutes: 55)).toIso8601String()};
      await _saveState();
      final c = _webDriveClient();
      if (c != null) _drive = drive.DriveApi(c);
      driveExpired = false;
      if (_uid == null) {
        await _startCommon(FirebaseAuth.instance.currentUser?.email, c);
      } else {
        status = 'Sincronizzata';
      }
      notifyListeners();
      unawaited(syncAll());
      return true;
    } catch (e) {
      debugPrint('Rinnovo Drive non riuscito: $e');
      return false;
    }
  }

  /// true se l'accesso a Drive sul web è scaduto o sta per scadere.
  bool get webDriveStale {
    if (!kIsWeb || !signedIn) return false;
    final w = _state['webDrive'];
    final exp = w is Map ? DateTime.tryParse('${w['exp']}') : null;
    return driveExpired || _drive == null || exp == null || exp.isBefore(DateTime.now().add(const Duration(minutes: 2)));
  }

  DateTime _nextTapRenew = DateTime(2000);
  bool _renewing = false;

  /// Chiamato a ogni tocco sul web: se serve, rinnova l'accesso a Drive (la
  /// finestrina di Google si apre e si chiude da sola). Se non riesce, riprova
  /// solo dopo 10 minuti per non disturbare.
  void renewDriveOnTap() {
    if (_renewing || !webDriveStale || DateTime.now().isBefore(_nextTapRenew)) return;
    _renewing = true;
    _nextTapRenew = DateTime.now().add(const Duration(seconds: 30));
    renewDrive().then((ok) {
      if (!ok) _nextTapRenew = DateTime.now().add(const Duration(minutes: 10));
    }).whenComplete(() => _renewing = false);
  }

  /// Scarica un file da Drive (iPhone/Mac: i file grandi stanno solo lì).
  Future<Uint8List?> _fetchDrive(String id) async {
    final api = _drive;
    if (api == null) {
      if (signedIn) {
        driveExpired = true;
        notifyListeners();
      }
      return null;
    }
    try {
      final m = await api.files.get(id, downloadOptions: drive.DownloadOptions.fullMedia) as drive.Media;
      final b = BytesBuilder(copy: false);
      await for (final c in m.stream) {
        b.add(c);
      }
      return b.takeBytes();
    } catch (e) {
      debugPrint('Download da Drive non riuscito: $e');
      if ('$e'.contains('401') || '$e'.contains('403') || '$e'.contains('nvalid')) {
        _drive = null;
        driveExpired = true;
        notifyListeners();
      }
      return null;
    }
  }

  /// Client per Google Drive sul web, dal token ottenuto all'accesso (se ancora valido).
  http.Client? _webDriveClient() {
    final w = _state['webDrive'];
    if (w is! Map) return null;
    final exp = DateTime.tryParse('${w['exp']}');
    if (exp == null || exp.isBefore(DateTime.now())) return null;
    return gauth.authenticatedClient(
        http.Client(),
        gauth.AccessCredentials(gauth.AccessToken('Bearer', '${w['t']}', exp.toUtc()), null, [drive.DriveApi.driveFileScope]));
  }

  /// Accede a Firebase con l'account Google. Android tiene in memoria il token
  /// Google anche per ore: se Firebase lo rifiuta come scaduto, lo butto e ne chiedo uno nuovo.
  Future<void> _firebaseFromGoogle(GoogleSignInAccount acc) async {
    Future<void> go() async {
      final auth = await acc.authentication;
      await FirebaseAuth.instance.signInWithCredential(
        GoogleAuthProvider.credential(idToken: auth.idToken, accessToken: auth.accessToken),
      );
    }

    try {
      await go();
    } on FirebaseAuthException catch (e) {
      if (e.code != 'invalid-credential' && e.code != 'user-token-expired') rethrow;
      await acc.clearAuthCache();
      await go();
    }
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
    Layers.me = _uid ?? '';
    email = mail;
    if (client != null) _drive = drive.DriveApi(client);
    _device = (_state['device'] as String?) ?? newId();
    _state['device'] = _device;
    await _saveState();
    _listen();
    unawaited(_repairFiles());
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

  /// 142. Ultima versione di ogni pagina che entrambi i dispositivi conoscono (confermata dal server).
  /// Serve a capire se una pagina è stata cambiata su due dispositivi senza che l'uno vedesse l'altro.
  Map<String, dynamic> get _synced => (_state['sh'] as Map<String, dynamic>?) ?? (_state['sh'] = <String, dynamic>{});

  /// Versione di ogni file (quando è stato caricato l'ultima volta), per scaricare di nuovo
  /// un PDF cambiato sull'altro dispositivo (testo delle scansioni, moduli compilati).
  Map<String, dynamic> get _fileVer =>
      (_state['fv'] as Map<String, dynamic>?) ?? (_state['fv'] = <String, dynamic>{});

  /// File appena riscaricati perché cambiati altrove ("quaderno/nome"): l'editor li riapre.
  static final updatedFiles = <String>{};

  /// Elenco dei file su Drive di un quaderno (PDF, foto, audio…), come nel documento del quaderno.
  Map<String, dynamic> _filesMap(String id) {
    final out = <String, dynamic>{};
    for (final e in _driveIds.entries) {
      if (!e.key.startsWith('$id/') || e.value == null) continue;
      final name = e.key.substring(id.length + 1);
      final v = _fileVer[e.key];
      out[name.replaceAll('.', '_')] = {'name': name, 'id': '${e.value}', if (v != null) 'v': v};
    }
    return out;
  }

  /// Una volta sola: rimette nell'elenco i file che i salvataggi precedenti avevano cancellato,
  /// così gli altri dispositivi scaricano i PDF mancanti (pagine bianche).
  Future<void> _repairFiles() async {
    if (_state['filesRepair'] == 1) return;
    try {
      final ids = {for (final k in _driveIds.keys) if (k.contains('/')) k.substring(0, k.indexOf('/'))};
      for (final id in ids) {
        final f = _filesMap(id);
        if (f.isEmpty) continue;
        final ref = _user.collection('notebooks').doc(id);
        final cur = (await ref.get()).data();
        if (cur == null || cur['deleted'] == true || cur['movedToShared'] == true) continue;
        await ref.set({'files': f, 'device': _device}, SetOptions(merge: true));
      }
      _state['filesRepair'] = 1;
      await _saveState();
    } catch (e) {
      debugPrint('Riparazione elenco file rimandata: $e');
    }
  }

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
      final shared = nb.isShared;
      final ref = shared ? _shared(nb.share) : _user.collection('notebooks').doc(id);
      if (shared && await _mergeBeforePush(nb, ref)) {
        await Storage.instance.save(nb, fromSync: true);
        remoteChanges.add(id);
      }
      final batch = _db.batch();
      var changed = false;
      final pushedNow = <String, String>{};
      if (nb.isOffice) {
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
        batch.set(pref, {
          'h': h,
          'n': n,
          'device': _device,
          'updated': DateTime.now().millisecondsSinceEpoch,
          // versione da cui sono partito: chi riceve capisce se ha sovrascritto una sua modifica
          if (!shared) 'p': '${_synced[key] ?? ''}',
        });
        if (!shared) pushedNow[key] = h;
        if (shared) _setBase(id, p);
      }
      if (shared) _setBasePages(id, nb);
      final meta = nb.toJson()..remove('pages');
      meta['order'] = [
        for (final p in nb.pages)
          (p.toJson()
            ..remove('s')
            ..remove('it'))
      ];
      meta['device'] = _device;
      meta['deleted'] = false;
      // senza questo il salvataggio cancellava l'elenco dei PDF e gli altri dispositivi vedevano pagine bianche
      if (!shared) meta['files'] = _filesMap(id);
      if (shared) {
        meta['nbId'] = id;
        meta.remove('lk');
        batch.set(ref, meta, SetOptions(merge: true));
      } else {
        batch.set(ref, meta);
      }
      await batch.commit();
      _synced.addAll(pushedNow);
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
    if (api == null && !nb.isShared) return;
    final dir = await Storage.instance.dirOf(nb.id);
    final docImages = <String>{};
    if (nb.isSlides) {
      final d = await Storage.instance.loadOffice(nb.id);
      for (final m in (d['media'] as List?) ?? []) {
        docImages.add('$m');
      }
    }
    if (nb.isDoc) {
      for (final op in await Storage.instance.loadDoc(nb.id)) {
        final ins = (op as Map)['insert'];
        if (ins is Map && ins['image'] != null) docImages.add('${ins['image']}');
      }
    }
    final names = <String>{
      ...docImages,
      if (nb.isDoc) 'originale.docx',
      if (nb.isSheet) 'originale.xlsx',
      if (nb.isSlides) 'originale.pptx',
      for (final p in nb.pages)
        if (p.isPdf) p.src,
      for (final p in nb.pages)
        for (final it in p.items)
          if (it.file.isNotEmpty) it.file,
      'thumb.png',
    };
    if (nb.isShared) {
      await _uploadSharedFiles(nb, dir, names);
      return;
    }
    final upAt = (_state['upAt'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
    _state['upAt'] = upAt;
    for (final name in names) {
      final key = '${nb.id}/$name';
      final f = File('${dir.path}/$name');
      if (_driveIds.containsKey(key) && !cloudActive && name != 'thumb.png' && await f.exists()) {
        // Android/Windows: se il file è cambiato dopo il caricamento lo aggiorno su Drive
        final mt = (await f.lastModified()).millisecondsSinceEpoch;
        final at = (upAt[key] as num?)?.toInt();
        if (at == null) {
          upAt[key] = mt; // da ora in poi tengo il conto delle modifiche
          await _saveState();
        } else if (mt > at + 2000) {
          try {
            await api!.files.update(drive.File(), '${_driveIds[key]}', uploadMedia: drive.Media(f.openRead(), await f.length()));
            final v = DateTime.now().millisecondsSinceEpoch;
            upAt[key] = mt;
            _fileVer[key] = v;
            await _user.collection('notebooks').doc(nb.id).set({
              'files': {name.replaceAll('.', '_'): {'name': name, 'id': '${_driveIds[key]}', 'v': v}},
              'device': _device,
            }, SetOptions(merge: true));
            await _saveState();
          } catch (e) {
            debugPrint('Aggiornamento su Drive rimandato $name: $e');
          }
        }
        continue;
      }
      if (_driveIds.containsKey(key)) {
        // iPhone/Mac: il file è già su Drive → lo tolgo dalla memoria del telefono
        if (cloudActive && !cloudIsRemote(f.path) && await f.exists()) {
          final id = '${_driveIds[key]}';
          final mt = (await f.lastModified()).millisecondsSinceEpoch;
          final at = (upAt[key] as num?)?.toInt();
          try {
            if (at != null && mt > at) {
              // modificato dopo il caricamento (es. testo delle scansioni): aggiorno la copia su Drive
              await api!.files.update(drive.File(), id, uploadMedia: drive.Media(f.openRead(), await f.length()));
              upAt[key] = mt;
              final v = DateTime.now().millisecondsSinceEpoch;
              _fileVer[key] = v;
              await _user.collection('notebooks').doc(nb.id).set({
                'files': {name.replaceAll('.', '_'): {'name': name, 'id': id, 'v': v}},
                'device': _device,
              }, SetOptions(merge: true));
              await _saveState();
            }
            cloudMarkRemote(f.path, id);
          } catch (e) {
            debugPrint('Aggiornamento su Drive rimandato $name: $e');
          }
        }
        continue;
      }
      if (!await f.exists()) continue;
      try {
        final folder = await _folderId();
        final meta = drive.File()
          ..name = '${nb.id}__$name'
          ..parents = [folder];
        final res = await api!.files.create(meta,
            uploadMedia: drive.Media(f.openRead(), await f.length()));
        _driveIds[key] = res.id;
        upAt[key] = (await f.lastModified()).millisecondsSinceEpoch;
        if (res.id != null) cloudMarkRemote(f.path, res.id!);
        await _user.collection('notebooks').doc(nb.id).set({
          'files': {name.replaceAll('.', '_'): {'name': name, 'id': res.id}}
        }, SetOptions(merge: true));
        await _saveState();
      } catch (e) {
        debugPrint('Upload rimandato $name: $e');
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Backup automatico settimanale su Google Drive (ne tiene 4)

  int get lastBackup => (_state['lastBackup'] as num?)?.toInt() ?? 0;
  bool _backingUp = false;

  Future<String?> weeklyBackup({bool force = false}) async {
    final api = _drive;
    if (!signedIn || api == null || _backingUp) return null;
    final st = await Storage.instance.loadSettings();
    if (!force && st['autoBackup'] == false) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && now - lastBackup < 7 * 86400000) return null;
    _backingUp = true;
    try {
      final path = await BackupService.create();
      final f = File(path);
      final q = await api.files.list(
          q: "name = 'Folio Backup' and mimeType = 'application/vnd.google-apps.folder' and trashed = false", spaces: 'drive');
      final folder = (q.files != null && q.files!.isNotEmpty)
          ? q.files!.first.id!
          : (await api.files.create(drive.File()
                ..name = 'Folio Backup'
                ..mimeType = 'application/vnd.google-apps.folder'))
              .id!;
      await api.files.create(
          drive.File()
            ..name = path.split(Platform.pathSeparator).last.split('/').last
            ..parents = [folder],
          uploadMedia: drive.Media(f.openRead(), await f.length()));
      final old = await api.files.list(
          q: "'$folder' in parents and trashed = false", orderBy: 'createdTime desc', spaces: 'drive', $fields: 'files(id,name)');
      for (final x in (old.files ?? <drive.File>[]).skip(4)) {
        try {
          await api.files.delete(x.id!);
        } catch (_) {}
      }
      _state['lastBackup'] = now;
      await _saveState();
      await f.delete();
      notifyListeners();
      return 'ok';
    } catch (e) {
      debugPrint('Backup automatico rimandato: $e');
      return null;
    } finally {
      _backingUp = false;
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
    _sharesSub?.cancel();
    _sharesSub = _user.collection('meta').doc('shares').snapshots().listen((s) {
      final codes = ((s.data()?['list'] as List?) ?? []).map((e) => '$e').toSet();
      for (final c in _sharedSubs.keys.toList()) {
        if (!codes.contains(c)) _sharedSubs.remove(c)?.cancel();
      }
      for (final c in codes) {
        _sharedSubs[c] ??= _shared(c).snapshots().listen((doc) {
          final d = doc.data();
          if (d == null) return;
          final members = ((d['members'] as List?) ?? []).map((e) => '$e');
          if (!members.contains(_uid)) return;
          // al primo avvio leggo comunque, poi ignoro le mie stesse modifiche
          final first = _firstSeen.add(c);
          if (d['device'] == _device && !first) return;
          unawaited(_pull('${d['nbId'] ?? c}', d, share: c));
        }, onError: (_) {});
      }
    }, onError: (_) {});
    _nbSub = _user.collection('notebooks').snapshots().listen((snap) {
      debugPrint('Sync: ${snap.docChanges.length} quaderni ricevuti');
      for (final ch in snap.docChanges) {
        final d = ch.doc.data();
        if (d == null) continue;
        if (d['device'] == _device) continue;
        if (d['movedToShared'] == true) continue;
        unawaited(_pull(ch.doc.id, d));
      }
    }, onError: (e) => debugPrint('Sync errore quaderni: $e'));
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

  Future<void> _pull(String id, Map<String, dynamic> d, {String share = ''}) async {
    try {
      if (share.isEmpty && d['deleted'] == true) {
        await Storage.instance.delete(id, fromSync: true);
        remoteChanges.add(id);
        return;
      }
      Notebook? local;
      try {
        local = await Storage.instance.load(id);
      } catch (_) {}
      final remoteUpdated = (d['updated'] as num?)?.toInt() ?? 0;
      if (share.isEmpty && local != null && local.updated >= remoteUpdated) {
        // pagine già aggiornate, ma i file (PDF, foto) possono arrivare dopo
        if (await _downloadFiles(id, d)) remoteChanges.add(id);
        return;
      }

      final ref = share.isEmpty ? _user.collection('notebooks').doc(id) : _shared(share);
      if (d['kind'] == 'doc' || d['kind'] == 'sheet' || d['kind'] == 'slides') {
        final pd = (await ref.collection('pages').doc('_doc').get()).data();
        final nb = Notebook.fromJson(Map<String, dynamic>.from(d)..['pages'] = <dynamic>[]);
        nb.updated = remoteUpdated;
        nb.share = share;
        await (await Storage.instance.dirOf(id)).create(recursive: true);
        await _downloadFiles(id, d, share: share);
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
      var needsPush = false;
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
          if (share.isEmpty && localPage != null) {
            final lc = jsonEncode({
              's': localPage.strokes.map((s) => s.toJson()).toList(),
              'it': localPage.items.map((i) => i.toJson()).toList(),
            });
            final lh = md5.convert(utf8.encode(lc)).toString();
            final base = _synced[key] as String?;
            final rh = '${pd['h']}', rp = '${pd['p'] ?? ''}';
            // la pagina è cambiata qui e là (o là partendo da una versione vecchia): non perdo la mia
            if (lh != rh && base != null && base.isNotEmpty && (lh != base || (rp.isNotEmpty && rp != base))) {
              await Conflicts.add(id, pm.id, lc, '${pd['device'] ?? ''}');
            }
          }
          _pushedHash[key] = '${pd['h']}';
          if (share.isEmpty) _synced[key] = '${pd['h']}';
          if (share.isNotEmpty) {
            if (localPage != null) {
              final m = _merge(localPage, pm.strokes, pm.items, _base(id, pm.id), preferLocal: false);
              final differs = m.$1.length != pm.strokes.length || m.$2.length != pm.items.length;
              pm.strokes = m.$1;
              pm.items = m.$2;
              if (differs) needsPush = true;
            }
            _setBase(id, pm);
          }
        } else if (localPage != null) {
          pm.strokes = localPage.strokes;
          pm.items = localPage.items;
        }
        pages.add(pm);
      }
      if (share.isNotEmpty && local != null) {
        // pagine aggiunte da me e non ancora arrivate all'altro
        final basePages = _basePages(id);
        final remoteIds = pages.map((p) => p.id).toSet();
        for (var i = 0; i < local.pages.length; i++) {
          final lp = local.pages[i];
          if (remoteIds.contains(lp.id) || basePages.contains(lp.id)) continue;
          pages.insert(i.clamp(0, pages.length), lp);
          needsPush = true;
        }
      }
      final nb = Notebook.fromJson(Map<String, dynamic>.from(d)..['pages'] = <dynamic>[]);
      nb.pages = pages;
      nb.updated = remoteUpdated;
      if (share.isNotEmpty) {
        nb.share = share;
        nb.lock = local?.lock ?? '';
        _setBasePages(id, nb);
      }
      await _downloadFiles(id, d, share: share);
      await Storage.instance.save(nb, fromSync: true);
      await _saveState();
      remoteChanges.add(id);
      if (needsPush) onLocalSave(nb);
    } catch (e) {
      debugPrint('Ricezione rimandata $id: $e');
    }
  }

  /// true se ha scaricato almeno un file.
  Future<bool> _downloadFiles(String id, Map<String, dynamic> d, {String share = ''}) async {
    final dir = await Storage.instance.dirOf(id);
    if (!await dir.exists()) await dir.create(recursive: true);
    if (share.isNotEmpty) {
      await _downloadSharedFiles(share, dir);
      return false;
    }
    final api = _drive;
    final files = (d['files'] as Map?) ?? {};
    var got = false;
    for (final v in files.values) {
      final m = Map<String, dynamic>.from(v as Map);
      final name = m['name'] as String;
      final f = File('${dir.path}/$name');
      final key = '$id/$name';
      final rv = (m['v'] as num?)?.toInt();
      // un file vuoto è un download interrotto: lo riprendo
      if (await f.exists() && (cloudIsRemote(f.path) || await f.length() > 0)) {
        _driveIds[key] ??= m['id'];
        if (cloudIsRemote(f.path) || rv == null) continue;
        final lv = (_fileVer[key] as num?)?.toInt() ?? (await f.lastModified()).millisecondsSinceEpoch;
        if (rv <= lv) {
          _fileVer[key] ??= rv;
          continue;
        }
        // cambiato sull'altro dispositivo: lo riscarico
      }
      // iPhone/Mac: non scarico i file grandi, li prendo da Drive solo quando apri il quaderno
      if (cloudActive && name != 'thumb.png' && !name.endsWith('.json')) {
        cloudAddRemote(f.path, m['id'] as String, 0);
        _driveIds['$id/$name'] = m['id'];
        continue;
      }
      if (api == null) continue;
      try {
        final media = await api.files.get(m['id'] as String,
            downloadOptions: drive.DownloadOptions.fullMedia) as drive.Media;
        // scarico in un file a parte e lo rinomino alla fine: mai un PDF a metà
        final part = File('${f.path}.part');
        final sink = part.openWrite();
        await media.stream.pipe(sink);
        if (await f.exists()) await f.delete();
        await part.rename(f.path);
        _driveIds[key] = m['id'];
        if (rv != null) _fileVer[key] = rv;
        final up = (_state['upAt'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
        _state['upAt'] = up;
        up[key] = (await f.lastModified()).millisecondsSinceEpoch; // scaricato, non modificato qui
        updatedFiles.add(key);
        got = true;
      } catch (e) {
        debugPrint('Download rimandato $name: $e');
      }
    }
    if (got) await _saveState();
    return got;
  }

  // ---------------------------------------------------------------------------
  // Quaderni condivisi in tempo reale

  StreamSubscription? _sharesSub;
  final Map<String, StreamSubscription> _sharedSubs = {};
  final Set<String> _firstSeen = {};

  DocumentReference<Map<String, dynamic>> _shared(String code) => _db.collection('shared').doc(code);

  // ---------------------------------------------------------------------------
  // Presenza in tempo reale nei file condivisi

  Future<void> setPresence(String share, String nbId, String where) async {
    if (!signedIn || share.isEmpty) return;
    try {
      await _shared(share).collection('presence').doc(_uid).set({
        'name': displayName,
        'nb': nbId,
        'where': where,
        'ts': DateTime.now().millisecondsSinceEpoch,
      });
    } catch (_) {}
  }

  Future<void> clearPresence(String share) async {
    if (!signedIn || share.isEmpty) return;
    try {
      await _shared(share).collection('presence').doc(_uid).delete();
    } catch (_) {}
  }

  /// Altre persone attive nell'ultimo minuto.
  Stream<List<Map<String, dynamic>>> presence(String share) {
    if (!signedIn || share.isEmpty) return const Stream.empty();
    return _shared(share).collection('presence').snapshots().map((q) {
      final now = DateTime.now().millisecondsSinceEpoch;
      return [
        for (final d in q.docs)
          if (d.id != _uid && now - ((d.data()['ts'] as num?)?.toInt() ?? 0) < 60000) d.data()
      ];
    });
  }

  Map<String, dynamic> get _bases =>
      (_state['bases'] as Map<String, dynamic>?) ?? (_state['bases'] = <String, dynamic>{});

  Set<String> _base(String id, String pageId) =>
      ((_bases['$id/$pageId'] as List?) ?? []).map((e) => '$e').toSet();

  void _setBase(String id, PageModel p) =>
      _bases['$id/${p.id}'] = [...p.strokes.map((s) => s.id), ...p.items.map((i) => i.id)];

  Set<String> _basePages(String id) => ((_bases['$id/_pages'] as List?) ?? []).map((e) => '$e').toSet();

  void _setBasePages(String id, Notebook nb) => _bases['$id/_pages'] = nb.pages.map((p) => p.id).toList();

  /// Unione a tre vie: tiene i tratti nuovi di entrambi e toglie quelli
  /// cancellati da uno dei due dopo l'ultima sincronizzazione.
  static (List<Stroke>, List<PageItem>) _merge(
      PageModel local, List<Stroke> rs, List<PageItem> ri, Set<String> base,
      {required bool preferLocal}) {
    final rIds = {...rs.map((s) => s.id), ...ri.map((i) => i.id)};
    final lIds = {...local.strokes.map((s) => s.id), ...local.items.map((i) => i.id)};
    bool keep(String id) => !(base.contains(id) && (!rIds.contains(id) || !lIds.contains(id)));
    final lItems = {for (final i in local.items) i.id: i};
    final lStrokes = {for (final s in local.strokes) s.id: s};
    final strokes = <Stroke>[
      for (final s in rs)
        if (keep(s.id)) preferLocal ? (lStrokes[s.id] ?? s) : s,
      for (final s in local.strokes)
        if (!rIds.contains(s.id) && keep(s.id)) s,
    ];
    final items = <PageItem>[
      for (final i in ri)
        if (keep(i.id)) preferLocal ? (lItems[i.id] ?? i) : i,
      for (final i in local.items)
        if (!rIds.contains(i.id) && keep(i.id)) i,
    ];
    return (strokes, items);
  }

  /// Prima di inviare: se l'altro ha cambiato una pagina, unisco le modifiche.
  Future<bool> _mergeBeforePush(Notebook nb, DocumentReference<Map<String, dynamic>> ref) async {
    var changed = false;
    for (final p in nb.pages) {
      final key = '${nb.id}/${p.id}';
      try {
        final pd = (await ref.collection('pages').doc(p.id).get()).data();
        if (pd == null || pd['h'] == _pushedHash[key]) continue;
        final n = (pd['n'] as num?)?.toInt() ?? 1;
        final buf = StringBuffer();
        for (var k = 0; k < n; k++) {
          final c = await ref.collection('pages').doc(p.id).collection('c').doc('$k').get();
          buf.write(c.data()?['d'] ?? '');
        }
        final content =
            jsonDecode(utf8.decode(gzip.decode(base64Decode(buf.toString())))) as Map<String, dynamic>;
        final rs = ((content['s'] as List?) ?? [])
            .map((e) => Stroke.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
        final ri = ((content['it'] as List?) ?? [])
            .map((e) => PageItem.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
        final m = _merge(p, rs, ri, _base(nb.id, p.id), preferLocal: true);
        p.strokes = m.$1;
        p.items = m.$2;
        _pushedHash[key] = '${pd['h']}';
        changed = true;
      } catch (_) {}
    }
    return changed;
  }

  static const int _fileChunk = 690000;

  Map<String, dynamic> get _sharedFiles =>
      (_state['shFiles'] as Map<String, dynamic>?) ?? (_state['shFiles'] = <String, dynamic>{});

  Future<void> _uploadSharedFiles(Notebook nb, Directory dir, Set<String> names) async {
    final ref = _shared(nb.share);
    for (final name in names) {
      final key = '${nb.share}/$name';
      if (_sharedFiles.containsKey(key) && name != 'thumb.png') continue;
      final f = File('${dir.path}/$name');
      if (!await f.exists()) continue;
      try {
        final bytes = await f.readAsBytes();
        final h = md5.convert(bytes).toString();
        if (_sharedFiles[key] == h) continue;
        final n = (bytes.length / _fileChunk).ceil().clamp(1, 2000);
        final fref = ref.collection('files').doc(name.replaceAll('.', '_').replaceAll('/', '_'));
        for (var k = 0; k < n; k++) {
          final part = bytes.sublist(k * _fileChunk, math.min(bytes.length, (k + 1) * _fileChunk));
          await fref.collection('c').doc('$k').set({'d': base64Encode(part)});
        }
        await fref.set({'name': name, 'n': n, 'h': h});
        _sharedFiles[key] = h;
        await _saveState();
      } catch (e) {
        debugPrint('File condiviso rimandato $name: $e');
      }
    }
  }

  Future<void> _downloadSharedFiles(String code, Directory dir) async {
    try {
      final files = await _shared(code).collection('files').get();
      for (final doc in files.docs) {
        final m = doc.data();
        final name = '${m['name']}';
        final f = File('${dir.path}/$name');
        final key = '$code/$name';
        if (await f.exists() && (name != 'thumb.png' || _sharedFiles[key] == m['h'])) continue;
        final n = (m['n'] as num?)?.toInt() ?? 1;
        final out = BytesBuilder(copy: false);
        for (var k = 0; k < n; k++) {
          final c = await doc.reference.collection('c').doc('$k').get();
          out.add(base64Decode('${c.data()?['d'] ?? ''}'));
        }
        await f.writeAsBytes(out.takeBytes());
        _sharedFiles[key] = '${m['h']}';
      }
      await _saveState();
    } catch (e) {
      debugPrint('Download condiviso rimandato: $e');
    }
  }

  static String _newCode() {
    const abc = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final r = math.Random.secure();
    return List.generate(12, (_) => abc[r.nextInt(abc.length)]).join();
  }

  /// Rende il quaderno condiviso e restituisce il codice d'invito.
  Future<String> shareNotebook(String id) async {
    if (!signedIn) throw 'Prima accedi con Google dalla nuvola in alto nella libreria';
    final nb = await Storage.instance.load(id);
    if (nb.isShared) return nb.share;
    if (nb.isLocked) throw 'Togli prima il PIN: un quaderno condiviso non può essere protetto';
    final code = _newCode();
    await _shared(code).set({
      'members': [_uid],
      'owner': _uid,
      'names': {_uid!: email ?? 'Io'},
      'nbId': id,
      'title': nb.title,
      'device': _device,
      'updated': DateTime.now().millisecondsSinceEpoch,
    });
    nb.share = code;
    await Storage.instance.save(nb, fromSync: true);
    _pushedHash.removeWhere((k, _) => k.startsWith('$id/'));
    await _push(id);
    await _user.collection('meta').doc('shares').set({
      'list': FieldValue.arrayUnion([code])
    }, SetOptions(merge: true));
    await _user.collection('notebooks').doc(id).set(
        {'movedToShared': true, 'device': _device, 'updated': DateTime.now().millisecondsSinceEpoch},
        SetOptions(merge: true));
    return code;
  }

  /// Entra in un quaderno condiviso con il codice. Restituisce l'id del quaderno.
  Future<String> join(String raw) async {
    if (!signedIn) throw 'Prima accedi con Google dalla nuvola in alto nella libreria';
    final code = raw.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    final snap = await _shared(code).get();
    final d = snap.data();
    if (!snap.exists || d == null) throw 'Codice non valido';
    await _shared(code).update({
      'members': FieldValue.arrayUnion([_uid]),
      'names.$_uid': email ?? 'Ospite',
    });
    await _user.collection('meta').doc('shares').set({
      'list': FieldValue.arrayUnion([code])
    }, SetOptions(merge: true));
    final fresh = (await _shared(code).get()).data()!;
    final id = '${fresh['nbId'] ?? code}';
    await _pull(id, fresh, share: code);
    return id;
  }

  /// Persone che partecipano al quaderno condiviso.
  Future<(String owner, Map<String, String> names, List<String> members)> members(String code) async {
    final d = (await _shared(code).get()).data() ?? {};
    final names = ((d['names'] as Map?) ?? {}).map((k, v) => MapEntry('$k', '$v'));
    return ('${d['owner'] ?? ''}', names, ((d['members'] as List?) ?? []).map((e) => '$e').toList());
  }

  String? get uid => _uid;

  Future<void> removeMember(String code, String memberUid) async {
    await _shared(code).update({
      'members': FieldValue.arrayRemove([memberUid])
    });
  }

  /// Esce dalla condivisione: il quaderno resta sul dispositivo come copia personale.
  Future<void> leave(String id) async {
    final nb = await Storage.instance.load(id);
    final code = nb.share;
    if (code.isEmpty) return;
    try {
      await _shared(code).update({
        'members': FieldValue.arrayRemove([_uid])
      });
    } catch (_) {}
    await _user.collection('meta').doc('shares').set({
      'list': FieldValue.arrayRemove([code])
    }, SetOptions(merge: true));
    _sharedSubs.remove(code)?.cancel();
    nb.share = '';
    _pushedHash.removeWhere((k, _) => k.startsWith('$id/'));
    await _user.collection('notebooks').doc(id).set({'movedToShared': false}, SetOptions(merge: true));
    await Storage.instance.save(nb);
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


/// 142. Pagine cambiate su due dispositivi: la versione che sarebbe andata persa resta qui finché scegli.
class Conflicts {
  static final count = ValueNotifier<int>(0);

  static Future<File> _file() async => File('${(await getApplicationDocumentsDirectory()).path}/conflitti.json');

  static Future<List<Map<String, dynamic>>> all() async {
    try {
      final f = await _file();
      if (!await f.exists()) return [];
      return [for (final e in jsonDecode(await f.readAsString()) as List) Map<String, dynamic>.from(e as Map)];
    } catch (_) {
      return [];
    }
  }

  static Future<void> _write(List<Map<String, dynamic>> l) async {
    await (await _file()).writeAsString(jsonEncode(l));
    count.value = l.length;
  }

  static Future<void> add(String nb, String page, String content, String device) async {
    final l = await all();
    l.removeWhere((e) => e['nb'] == nb && e['page'] == page);
    l.add({'nb': nb, 'page': page, 'c': content, 'at': DateTime.now().millisecondsSinceEpoch, 'dev': device});
    while (l.length > 40) {
      l.removeAt(0);
    }
    await _write(l);
  }

  static Future<List<Map<String, dynamic>>> of(String nb) async => (await all()).where((e) => e['nb'] == nb).toList();

  static Future<void> remove(String nb, String page) async {
    final l = await all();
    l.removeWhere((e) => e['nb'] == nb && e['page'] == page);
    await _write(l);
  }
}
