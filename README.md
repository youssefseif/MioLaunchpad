# MioLaunchpad

Sostituto del Launchpad di macOS scritto in Swift e AppKit: un solo target
SwiftPM, nessuna dipendenza esterna, solo framework di sistema (AppKit,
QuartzCore, Core Image). Si apre a schermo intero su una finestra borderless di
livello `.floating`, mostra le app installate in una griglia e si chiude alla
selezione o con Esc.

L'ho scritto perché il Launchpad di sistema mi stava stretto: volevo la stessa
interazione, con il controllo sul layout e senza il costo GPU del blur dal vivo.

## Come si presenta

![La griglia con le tue app](docs/screenshot-griglia.png)

La pagina delle tue app: 42 icone, 7 colonne per 6 righe.

![Una cartella aperta](docs/screenshot-cartella.png)

Una cartella aperta. Il pannello cresce dal rettangolo dell'icona e le icone
dentro hanno la stessa misura di quelle della griglia.

![La pagina delle app di sistema](docs/screenshot-app-di-sistema.png)

La pagina delle app di sistema, sopra il wallpaper sfocato.

## Interazione

- **Griglia** di 42 icone per pagina (7×6) su `NSCollectionView`. Le pagine sono
  affiancate in un nastro orizzontale (`PageHostView`): lo swipe sposta il frame
  del nastro, non ricrea le celle.
- **Due gruppi** separati, app dell'utente e app di sistema, ognuno ordinato per
  data di aggiunta del bundle.
- **Cartelle**: trascini un'icona sopra un'altra e la cartella nasce. Si apre
  con un click, si rinomina e si scioglie dal menu contestuale. Il pannello
  entra con una trasformazione di layer che parte dal rettangolo dell'icona.
- **Riordino con drag & drop**; l'ordine e le cartelle finiscono in
  `~/.classic_launchpad_state.json`.
- **Modifica layout** con ⌥ tenuto premuto, oppure dal menu contestuale. Le
  icone oscillano e compare la × per cestinare, solo per le app non di sistema.
- **Ricerca incrementale**: inizi a digitare e la griglia si filtra. Esc prima
  svuota la ricerca, poi esce dal layout, poi chiude.
- **Tastiera**: frecce con ripetizione automatica, Invio per aprire, Esc per
  uscire.
- **Multi-monitor**: la finestra si apre sullo schermo sotto il puntatore.
- **Click e pressione lunga sono eventi diversi**: un `mouseUp` entro 4 pt dal
  `mouseDown`, senza drag attivo, attiva l'elemento e chiude la finestra. Se il
  puntatore si muove, la griglia resta aperta e l'icona si sposta.

## Requisiti e compilazione

Se non vuoi compilare, il bundle pronto è nella [release v2.0](https://github.com/youssefseif/MioLaunchpad/releases/latest):
scarica lo zip, scompattalo e sposta l'app dove vuoi. Quella build è arm64,
quindi solo Apple Silicon.

- macOS 13 o successivo.
- Xcode Command Line Tools (`xcode-select --install`). Xcode intero non serve.

```sh
git clone https://github.com/youssefseif/MioLaunchpad.git
cd MioLaunchpad
swift build -c release
```

Il binario esce in `.build/release/CleanLaunchpad`.

SwiftPM produce un eseguibile, non un bundle. Per averlo nel Finder con la sua
icona, il bundle va costruito a mano:

```sh
APP=~/Applications/MioLaunchpad.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/CleanLaunchpad "$APP/Contents/MacOS/MioLaunchpad"
cp Packaging/Info.plist "$APP/Contents/"
cp Packaging/AppIcon.icns "$APP/Contents/Resources/"
codesign -s - -f "$APP"
open "$APP"
```

Il bundle id è `com.aristotle.miolaunchpad`: è il dominio dei default, quindi
cambiarlo significa perdere le impostazioni già salvate.

## Com'è fatto dentro

- **Scansione**: `AppScanner` legge `/Applications`, `/System/Applications`,
  `/System/Applications/Utilities` e `~/Applications` e riconosce i bundle
  `.app`.
- **Icone**: `IconStore` le carica su una `DispatchQueue` dedicata con qos
  `.userInitiated`, risolvendo i symlink prima di chiedere l'icona (Safari in
  `/Applications` è un collegamento). La cella parte con l'icona generica
  (`NSImage.applicationIconName`) e si aggiorna in place quando il lotto è
  pronto: nessun reload della collection view.
- **Sfondo wallpaper**: pipeline Core Image (`clampedToExtent` +
  `applyingGaussianBlur` + `cropped`), calcolata su un buffer ridotto a 1280 px
  sul lato lungo, poi riscalata alla dimensione in pixel dello schermo. Velo
  scuro al 18% e tinta al 3,5% sono cotti nella stessa `CGImage`. Cache per
  `CGDirectDisplayID` con chiave `v2 | raggio | velo | tinta | path | mtime |
  dimensioni | scaling | clipping | fillColor`: si ricostruisce solo quando uno
  di questi cambia, quindi ritoccare sfocatura, velo o tinta rifà l'immagine. La
  copia sfocata finisce anche su disco in
  `~/Library/Caches/com.aristotle.miolaunchpad/`
  (`wallpaper-v2-<displayID>.png` con accanto il file `.key`): il file del
  wallpaper si riapre solo quando la chiave cambia, quindi il permesso sulla
  cartella che lo contiene serve una volta sola. Il numero della versione sta
  nel nome del file: all'avvio i file delle versioni precedenti si cancellano.
- **Celle**: rasterizzate (`shouldRasterize` alla scala del display) quando sono
  ferme, spente durante hover, jiggle, drop e morph. Al passaggio del mouse
  l'icona non si ingrandisce: compare un riquadro scuro leggero dietro di lei. Il pannello delle cartelle
  ha `shadowPath` esplicito per non far dedurre la forma dall'ombra.
- **Animazione di apertura**: si anima solo `pageContainerView` (fade 0→1 e
  scala 1,04→1 in 0,25 s). Lo sfondo non cambia dimensione, quindi non
  ricostruisce il layer.

## Sfondo: tre modalità

```sh
defaults write com.aristotle.miolaunchpad backgroundMode wallpaper   # default
defaults write com.aristotle.miolaunchpad backgroundMode glass       # blur dal vivo
defaults write com.aristotle.miolaunchpad backgroundMode solid       # gradiente scuro
```

- **wallpaper**: prende `NSWorkspace.desktopImageURL(for:)` e
  `desktopImageOptions(for:)` di ogni schermo, applica la stessa scalatura del
  sistema (riempi, adatta, stira, centro, con `allowClipping` che distingue
  cover e contain), sfoca una volta sola e mostra il risultato come layer
  opaco.
- **glass**: il percorso storico, un `NSVisualEffectView` con materiale
  `.underWindowBackground` e blending `.behindWindow`. Blur dal vivo di tutto il
  desktop, tenuto come ripiego.
- **solid**: gradiente scuro opaco, nessun effetto.

Per provare una modalità senza toccare i default:
`LAUNCHPAD_BACKGROUND_MODE=wallpaper ./CleanLaunchpad`.

Il limite di **wallpaper** è strutturale: la sorgente è l'immagine del desktop,
non lo screenshot dal vivo. Le finestre aperte dietro non compaiono sfocate.

## Peso

Misure fatte sul mio Mac (M4 Pro, 20 core GPU), launchpad aperto e fermo:

| Voce | Valore |
| --- | --- |
| Binario | 664 KB, 672 KB il bundle completo |
| Memoria | circa 130 MB di footprint fisico, picco 238 MB al primo disegno |
| CPU dell'app da fermo | 0% |
| GPU in wallpaper | 0–0,6% (picco 6%) |
| GPU in glass | 61–63% (picco 66%) |
| GPU in solid | 0–0,5% (picco 12%) |
| GPU durante l'apertura | 38–44% per meno di 0,5 s |
| CPU del WindowServer | 5–8% in wallpaper, circa 50% in glass |

Metodo: `Device Utilization %` da `ioreg` ogni 0,5 s per 20 s, tre cicli per
modalità. Gli fps reali dell'animazione non sono misurati, quindi i valori GPU
descrivono il carico, non la fluidità.

130 MB di footprint per un'app che tiene in RAM le icone di un centinaio di app
e una copia sfocata del wallpaper a risoluzione piena sono nella norma. Il costo
da controllare è la GPU, ed è la ragione per cui il default non è più `glass`.

## Gesti del trackpad

I gesti a 4 e 5 dita non stanno in questa app: li gestisce **TrackpadMapper**,
un programma separato che qui non è incluso. Nel repo c'è
`extra/Configura-TrackpadMapper.command`, che gli scrive dentro la
configurazione.

Lo script:

1. esporta un backup delle preferenze attuali sul Desktop;
2. chiude TrackpadMapper (l'app riscrive le sue preferenze all'uscita, quindi
   scriverle con l'app aperta le fa perdere);
3. scrive il preset nel dominio `com.trackpadmapper.app`;
4. riapre TrackpadMapper.

Preset:

- swipe in basso a 4 dita, o pinch verso l'interno con 4 o 5 dita: apre
  MioLaunchpad;
- swipe in alto a 4 dita, o pinch verso l'esterno: chiude MioLaunchpad
  (`tell application "MioLaunchpad" to quit`);
- bordo destro per i brani, bordo sinistro libero;
- interruttore generale attivo.

Percorso di default: `~/Desktop/MioLaunchpad.app`. Se l'app sta altrove, va
passato come argomento:

```sh
./extra/Configura-TrackpadMapper.command "/Applications/MioLaunchpad.app"
```

TrackpadMapper deve stare in `/Applications` e avere il permesso Accessibilità,
altrimenti i gesti non vengono consegnati.

## Limiti noti

- In modalità **wallpaper** le finestre dietro non sono sfocate.
- Non c'è un bundle firmato né un installer: il `.app` lo costruisci tu, e
  macOS può chiedere conferma al primo avvio.
- Le app fuori dalle quattro cartelle scandite non compaiono nella griglia.
- L'app non modifica il Launchpad di sistema e non interferisce con il Dock.

## Come è nato

L'app l'ho scritta io, il codice no: ho usato **Freebuff** con l'assistente AI
(modello DeepSeek V4). Io ho definito cosa doveva fare, provato ogni funzione
sul mio Mac, misurato GPU e memoria e chiesto di rifare le parti che non
andavano; l'assistente ha scritto il codice. Il repository è mio e le decisioni
su cosa entra sono mie. Se trovi qualcosa da migliorare, apri una issue o manda
una pull request: i suggerimenti sono ben accetti, poi decido io cosa viene
mergiato.

Nessun codice, font o immagine di terzi: solo framework di sistema. L'aspetto
si ispira al Launchpad di macOS ma non contiene materiale di Apple: le icone
sono quelle delle app installate sul Mac. TrackpadMapper, citato sopra, è di
altri autori e non è ridistribuito qui.

## Licenza

MIT. Il testo completo è nel file [LICENSE](LICENSE): puoi usare, modificare e
ridistribuire il codice, anche in progetti commerciali, mantenendo il copyright
e la licenza insieme al codice.
