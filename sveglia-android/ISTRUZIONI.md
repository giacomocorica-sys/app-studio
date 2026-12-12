# Aurora: installazione e uso

Aurora è composta da due app con lo stesso nome:

- **Aurora.apk** va sul telefono. Serve per le impostazioni, le statistiche e la sveglia di riserva.
- **Aurora-Watch.apk** va sul Galaxy Watch 8. Ascolta il sonno e ti sveglia con la vibrazione.

## 1. Telefono (Galaxy S26 Ultra)

1. Apri `Aurora.apk` dal telefono, dai File o dai Download.
2. Se te lo chiede, attiva «Consenti da questa fonte» e tocca Installa.
3. Apri Aurora e consenti le notifiche.

## 2. Orologio, con ADB via Wi-Fi dal Galaxy Book

**Sull'orologio**

1. Vai su Impostazioni › Info sull'orologio › Info software e tocca «Versione software» 5 volte, così si attivano le Opzioni sviluppatore.
2. Vai su Impostazioni › Opzioni sviluppatore e attiva «Debug ADB» e «Debug via Wi-Fi» (o «Debug wireless»).
3. Collega l'orologio alla **stessa rete Wi-Fi** del computer. Il Bluetooth da solo non basta.
4. In «Debug wireless» tocca «Associa nuovo dispositivo». L'orologio mostra un **codice** e un indirizzo come `192.168.1.23:41234`.

**Sul computer (Windows)**

1. Scarica gli «SDK Platform-Tools» di Android dal sito developer.android.com, poi estrai lo zip, per esempio in `C:\platform-tools`.
2. Copia `Aurora-Watch.apk` nella stessa cartella e aprila nel Terminale.
3. Esegui questi comandi, usando gli indirizzi che vedi sull'orologio:

```
.\adb pair 192.168.1.23:41234        (porta di associazione + codice a 6 cifre)
.\adb connect 192.168.1.23:XXXXX     (porta mostrata nella schermata «Debug wireless»)
.\adb install -r Aurora-Watch.apk
```

Se compare `Success`, l'installazione è riuscita. Ora disattiva «Debug via Wi-Fi» sull'orologio, perché consuma batteria.

**Senza computer:** puoi fare la stessa cosa dal telefono con un'app ADB come «Bugjaeger». Associa l'orologio con lo stesso codice e installa l'APK.

## 3. Primo avvio sull'orologio

1. Apri Aurora sull'orologio e consenti **Sensori** e **Notifiche**.
2. Apri Aurora sul telefono una volta: le impostazioni arrivano da sole all'orologio. Sull'orologio le vedi riassunte sotto il titolo.

## 4. Ogni sera

1. Quando vai a letto, apri Aurora sull'orologio e tocca **«Vado a letto»**.
2. L'orologio capisce da solo quando ti addormenti: quando resti fermo e il battito è calmo per il numero di minuti impostato, segna come ora di addormentamento l'inizio di quel periodo.
3. Calcola l'obiettivo: ora in cui ti sei addormentato + le ore di sonno scelte.
4. Nella finestra intorno all'obiettivo vibra al primo segno di sonno leggero, cioè un piccolo movimento, il battito che sale o diventa più irregolare.
5. All'**orario massimo** suona comunque. È programmato come una sveglia di sistema, quindi suona anche se l'app venisse chiusa.
6. Sull'orologio scegli **Sono sveglio** per spegnere oppure **Ancora N min** per rimandare. Se chiudi la schermata scorrendo, conta come «rimanda».
7. Se non la spegni entro il ritardo che hai impostato, suona il **telefono** come riserva. Il telefono suona anche se l'orologio si spegne del tutto, poco dopo l'orario massimo.

## Impostazioni (sul telefono)

| Voce | Cosa fa |
|---|---|
| Ore di sonno | Quanto vuoi dormire, contato da quando ti addormenti davvero |
| Finestra prima / dopo | Quanto prima e quanto dopo l'obiettivo può svegliarti |
| Orario massimo | Limite invalicabile |
| Orario minimo | Facoltativo: non suona mai prima di quest'ora |
| Risvegli lunghi | Ignora, recupera il tempo passato sveglio (sposta l'obiettivo) oppure riparti da capo |
| Soglia risveglio lungo | Dopo quanti minuti svegli si conta come risveglio lungo |
| Minuti fermo e calmo | Quanto devi restare fermo perché conti come addormentato |
| Se non lo rileva entro… usa letto + margine | Ripiego se l'orologio non riesce a capire quando ti sei addormentato |
| Sensibilità | Alta = ti sveglia anche ai segnali più deboli di sonno leggero |
| Vibrazione crescente, rimando, riserva | Come e quanto insiste la sveglia |
| Risparmio batteria | Legge il battito solo nella prima ora e vicino alla finestra |

## Batteria

Aurora tiene attivi accelerometro e battito tutta la notte, quindi conviene andare a letto con l'orologio carico almeno al 40%. Se consuma troppo, attiva «Risparmio batteria».

## Aggiornamenti

- L'app sul telefono controlla da sola se ci sono aggiornamenti, al massimo ogni 6 ore, e chiede se installarli.
- Anche l'app sull'orologio prova ad aggiornarsi da sola, ma alcuni orologi non permettono di installare app da dentro un'app. In quel caso ripeti il comando `adb install -r Aurora-Watch.apk` con il file nuovo.

## Da sapere

- Le fasi del sonno sono una **stima** fatta da Aurora con movimento e battito, non quelle di Samsung Health. Nelle prime notti confronta le statistiche con come ti senti al risveglio, e se serve regola sensibilità e minuti di stabilità.
- È la prima versione e non è ancora stata provata su un orologio vero. Per le prime notti tieni anche una sveglia normale.
