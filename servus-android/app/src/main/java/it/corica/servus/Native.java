package it.corica.servus;

import android.Manifest;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Bundle;
import android.provider.MediaStore;
import android.speech.RecognitionListener;
import android.speech.RecognizerIntent;
import android.speech.SpeechRecognizer;

import androidx.core.content.FileProvider;

import com.google.mlkit.vision.common.InputImage;
import com.google.mlkit.vision.text.TextRecognition;
import com.google.mlkit.vision.text.latin.TextRecognizerOptions;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.File;
import java.util.ArrayList;

/** Microfono (riconoscimento vocale) e lettura del testo dalle foto. */
final class Native {
    static final int REQ_MIC = 21, REQ_CAM = 31, REQ_GAL = 32;
    private final MainActivity a;
    private SpeechRecognizer sr;
    private String sttId, sttLang, ocrId;
    private File photo;

    Native(MainActivity a) { this.a = a; }

    // ---------------------------------------------------------------- voce
    void listen(String lang, String id) {
        a.runOnUiThread(() -> {
            sttId = id;
            sttLang = lang == null || lang.isEmpty() ? "de-AT" : lang;
            if (a.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                a.requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO}, REQ_MIC);
                return;
            }
            startStt();
        });
    }

    void onPermission(int req, boolean ok) {
        if (req != REQ_MIC) return;
        if (ok) startStt();
        else sttDone(false, null, "Serve il permesso del microfono");
    }

    private void startStt() {
        if (!SpeechRecognizer.isRecognitionAvailable(a)) { sttDone(false, null, "Riconoscimento vocale non disponibile: installa o attiva l'app Google"); return; }
        try { if (sr != null) sr.destroy(); } catch (Exception ignored) { }
        sr = SpeechRecognizer.createSpeechRecognizer(a);
        sr.setRecognitionListener(new RecognitionListener() {
            @Override public void onResults(Bundle r) {
                ArrayList<String> l = r.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION);
                sttDone(l != null && !l.isEmpty(), l, "Non ho capito, riprova");
            }
            @Override public void onError(int e) {
                String m = e == SpeechRecognizer.ERROR_NO_MATCH || e == SpeechRecognizer.ERROR_SPEECH_TIMEOUT ? "Non ho sentito nulla, riprova"
                        : e == SpeechRecognizer.ERROR_NETWORK || e == SpeechRecognizer.ERROR_NETWORK_TIMEOUT ? "Serve internet (oppure scarica il tedesco per il riconoscimento offline)"
                        : e == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS ? "Serve il permesso del microfono" : "Riconoscimento non riuscito (" + e + ")";
                sttDone(false, null, m);
            }
            @Override public void onReadyForSpeech(Bundle b) { }
            @Override public void onBeginningOfSpeech() { }
            @Override public void onRmsChanged(float v) { }
            @Override public void onBufferReceived(byte[] b) { }
            @Override public void onEndOfSpeech() { }
            @Override public void onPartialResults(Bundle b) { }
            @Override public void onEvent(int t, Bundle b) { }
        });
        Intent i = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
        i.putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM);
        i.putExtra(RecognizerIntent.EXTRA_LANGUAGE, sttLang);
        i.putExtra(RecognizerIntent.EXTRA_LANGUAGE_PREFERENCE, sttLang);
        i.putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 5);
        i.putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, a.getPackageName());
        try { sr.startListening(i); } catch (Exception e) { sttDone(false, null, "Riconoscimento non riuscito"); }
    }

    private void sttDone(boolean ok, ArrayList<String> alts, String err) {
        try {
            JSONObject o = new JSONObject();
            o.put("ok", ok);
            JSONArray arr = new JSONArray();
            if (alts != null) for (String s : alts) arr.put(s);
            o.put("alts", arr);
            if (!ok) o.put("err", err);
            String id = sttId == null ? "" : sttId;
            a.js("window.__sttResult&&window.__sttResult(" + JSONObject.quote(id) + "," + JSONObject.quote(o.toString()) + ")");
        } catch (Exception ignored) { }
    }

    // ---------------------------------------------------------------- foto → testo
    void ocrPhoto(String src, String id) {
        a.runOnUiThread(() -> {
            ocrId = id;
            try {
                if ("camera".equals(src)) {
                    File dir = new File(a.getCacheDir(), "photos");
                    dir.mkdirs();
                    photo = new File(dir, "foto.jpg");
                    Uri u = FileProvider.getUriForFile(a, "it.corica.servus.app.files", photo);
                    Intent i = new Intent(MediaStore.ACTION_IMAGE_CAPTURE);
                    i.putExtra(MediaStore.EXTRA_OUTPUT, u);
                    i.addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION | Intent.FLAG_GRANT_READ_URI_PERMISSION);
                    a.startActivityForResult(i, REQ_CAM);
                } else {
                    Intent i = new Intent(Intent.ACTION_GET_CONTENT);
                    i.setType("image/*");
                    a.startActivityForResult(Intent.createChooser(i, "Scegli una foto"), REQ_GAL);
                }
            } catch (Exception e) { ocrDone(false, "", "Non riesco ad aprire la fotocamera"); }
        });
    }

    boolean onResult(int req, int res, Intent data) {
        if (req != REQ_CAM && req != REQ_GAL) return false;
        if (res != android.app.Activity.RESULT_OK) { ocrDone(false, "", "Nessuna foto"); return true; }
        try {
            Uri u = req == REQ_CAM ? Uri.fromFile(photo) : (data != null ? data.getData() : null);
            if (u == null) { ocrDone(false, "", "Nessuna foto"); return true; }
            InputImage img = InputImage.fromFilePath(a, u);
            TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS).process(img)
                    .addOnSuccessListener(t -> ocrDone(true, t.getText(), null))
                    .addOnFailureListener(e -> ocrDone(false, "", "Non sono riuscito a leggere il testo"));
        } catch (Exception e) { ocrDone(false, "", "Non sono riuscito a leggere la foto"); }
        return true;
    }

    private void ocrDone(boolean ok, String text, String err) {
        try {
            JSONObject o = new JSONObject();
            o.put("ok", ok && text != null && !text.trim().isEmpty());
            o.put("text", text == null ? "" : text);
            if (!o.getBoolean("ok")) o.put("err", err == null ? "Nella foto non c'è testo leggibile" : err);
            String id = ocrId == null ? "" : ocrId;
            a.js("window.__ocrResult&&window.__ocrResult(" + JSONObject.quote(id) + "," + JSONObject.quote(o.toString()) + ")");
        } catch (Exception ignored) { }
    }

    void destroy() { try { if (sr != null) sr.destroy(); } catch (Exception ignored) { } }
}
