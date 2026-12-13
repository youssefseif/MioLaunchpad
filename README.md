# MioLaunchpad

Sostituto del Launchpad di macOS scritto in Swift e AppKit, senza dipendenze
esterne. Apre a schermo intero, mostra le app installate in una griglia, e si
chiude appena scegli una app o premi Esc.

L'ho scritto io, con l'aiuto di un assistente AI, e ho provato e misurato a mano
ogni scelta (vedi le sezioni "Peso" e "Limiti noti"). Il progetto cerca di
imitare il vecchio Launchpad di macOS 10.15: non usa codice né immagini di
Apple, prende solo le icone dalle app già installate sul Mac.

## Cosa fa

- **Griglia di 42 icone** (7 colonne × 6 righe) per pagina, con cambio pagina
  via swipe orizzontale, frecce ‹ › o pallini in basso.
- **App personali e app di sistema separate** in due gruppi, ognuno ordinato per
  data di aggiunta al Mac.
- **Cartelle**: trascini un'icona sopra un'altra e nasce la cartella. Si apre
  con un click, si rinomina dal menu, si scioglie dal menu della cartella.
- **Riordino con drag & drop**; il layout resta salvato su disco tra un avvio e
  l'altro.
- **Modifica layout**: tieni premuto ⌥ (oppure "Modifica layout" dal menu
  contestuale). Le icone tremolano e compare la × per cestinare le app non di
  sistema.
- **Ricerca immediata**: inizi a digitare e la griglia si filtra. Esc cancella
  la ricerca, poi esce dal layout, poi chiude.
- **Tastiera**: frecce per muoverti, Invio per aprire, Esc per chiudere.
- **Multi-monitor**: si apre sullo schermo dove sta il puntatore.
- **Click su un'icona** = l'app parte e il launchpad si chiude subito. **Premere
  e tenere premuto** serve a spostare l'icona, quindi la griglia resta aperta.

## Requisiti

- macOS 13 o successivo.
- Xcode Command Line Tools (`xcode-select --install`). Non serve Xcode.

## Compilare

```sh
git clone https://github.com/youssefseif/MioLaunchpad.git
cd MioLaunchpad
swift build -c release
```

Il binario esce in `.build/release/CleanLaunchpad`.

## Installare come app

SwiftPM produce un eseguibile, non un bundle. Per averlo nel Finder con la sua
icona, crea il bundle a mano e copiaci dentro il binario:

```sh
APP=~/Applications/MioLaunchpad.app
mkdir -p "$APP/Contents/MacOS"
cp .build/release/CleanLaunchpad "$APP/Contents/MacOS/MioLaunchpad"
codesign -s - -f "$APP"
open "$APP"
```

Il bundle id è `com.aristotle.miolaunchpad`: è il dominio dei default e non va
cambiato se vuoi tenere le impostazioni già salvate.

Il layout (ordine delle icone e cartelle) sta in
`~/.classic_launchpad_state.json`.

## Sfondo: tre modalità e costo

La modalità si sceglie con il default `backgroundMode` del bundle:

```sh
defaults write com.aristotle.miolaunchpad backgroundMode wallpaper   # default
defaults write com.aristotle.miolaunchpad backgroundMode glass       # blur live
defaults write com.aristotle.miolaunchpad backgroundMode solid       # gradiente scuro
```

- **wallpaper** (default): legge l'immagine del desktop di ogni schermo
  (`NSWorkspace.desktopImageURL` e `desktopImageOptions`), la scala come fa il
  sistema (riempi, adatta, stira, centro), la sfoca una volta sola con Core
  Image (`CIAffineClamp` + `CIGaussianBlur`), ci cuoce dentro un velo scuro al
  18% e la tinta, e la mostra come layer opaco. La copia sfocata resta in cache
  per schermo e si rifà solo se cambiano percorso, data di modifica o dimensione
  in pixel del wallpaper.
- **glass**: il vecchio `NSVisualEffectView` (`.underWindowBackground`,
  `.behindWindow`), cioè blur dal vivo di tutto il desktop. È la modalità più
  costosa ed è tenuta come ripiego.
- **solid**: un gradiente scuro opaco, nessun effetto.

Per provare una modalità senza toccare i default:
`LAUNCHPAD_BACKGROUND_MODE=wallpaper ./CleanLaunchpad`.

Il limite vero di **wallpaper** è che lo sfondo è l'immagine del desktop, non
una copia dal vivo: le finestre aperte dietro non si vedono sfocate, si vede
solo il wallpaper sfocato.

## Peso

Numeri misurati sul mio Mac (M4 Pro, 20 core GPU), con il launchpad aperto e
fermo:

| Voce | Valore |
| --- | --- |
| Binario | 664 KB sul disco, 672 KB il bundle completo |
| Memoria (footprint fisico) | circa 130 MB a regime, picco 238 MB durante il primo disegno |
| CPU dell'app | 0% da fermo |
| GPU, modalità wallpaper | 0–0,6% (picco 6%) |
| GPU, modalità glass | 61–63% (picco 66%) |
| GPU, modalità solid | 0–0,5% (picco 12%) |
| GPU nell'istante di apertura | 38–44% per meno di mezzo secondo, in wallpaper e solid |
| CPU del WindowServer | 5–8% in wallpaper, circa 50% in glass |

Metodo: `Device Utilization %` letto da `ioreg` ogni 0,5 s per 20 s, tre cicli
per modalità. Non ho misurato gli fps reali dell'animazione.

In pratica: 130 MB e 664 KB di binario sono nella norma per un'app AppKit che
tiene in memoria le icone di un centinaio di app e una copia sfocata del
wallpaper a risoluzione piena. Il costo da tenere d'occhio non è la memoria ma
la GPU, e per questo il default non è più `glass`.

## Preset TrackpadMapper

I gesti a 4–5 dita non stanno in questa app: passano da **TrackpadMapper**, un
programma separato che non è incluso qui. Nel repo c'è
`extra/Configura-TrackpadMapper.command`, uno script che gli scrive dentro la
configurazione dei gesti.

Doppio click e lo script:

1. salva un backup delle impostazioni attuali sul Desktop;
2. chiude TrackpadMapper (l'app riscrive le sue preferenze all'uscita, quindi
   scriverle con l'app aperta le farebbe perdere);
3. scrive il preset nel dominio `com.trackpadmapper.app`;
4. riapre TrackpadMapper.

Il preset imposta:

- swipe verso il basso a 4 dita, e pinch con 4 o 5 dita verso l'interno: apre
  MioLaunchpad;
- swipe verso l'alto a 4 dita, e pinch verso l'esterno: chiude MioLaunchpad
  (`tell application "MioLaunchpad" to quit`);
- bordi: destro per i brani, sinistro libero;
- interruttore generale attivo.

Il percorso di default dell'app è `~/Desktop/MioLaunchpad.app`. Se l'hai messa
altrove, passalo come argomento:

```sh
./extra/Configura-TrackpadMapper.command "/Applications/MioLaunchpad.app"
```

Serve TrackpadMapper installato in `/Applications` e il permesso Accessibilità
concesso a TrackpadMapper, altrimenti i gesti non partono.

## Limiti noti

- Le finestre dietro non vengono sfocate in modalità `wallpaper` (vedi sopra).
- Non c'è ancora un installer firmato: il bundle lo costruisci tu, e macOS
  potrebbe chiedere conferma al primo avvio.
- Se un'app non compare nella griglia, quasi sempre è perché sta fuori da
  `/Applications` o dentro una sottocartella non prevista.
- L'app non modifica il Launchpad di sistema: quello resta dov'è.

## Crediti

- Codice scritto da Youssef Seif con l'aiuto di un assistente AI (Buffy, dentro
  Freebuff). Le decisioni, le prove e le misure sono mie: l'assistente ha
  scritto buona parte del codice, io l'ho diretto, provato e corretto.
- Nessun codice, font o immagine di terzi: solo framework di sistema (AppKit,
  QuartzCore, Core Image). L'aspetto si ispira al Launchpad di macOS, ma non
  contiene materiale di Apple.
- TrackpadMapper, citato sopra, è un progetto separato di altri autori: qui non
  è incluso né ridistribuito.
- Grazie a chi ha fatto e mantiene SwiftPM e AppKit, che sono tutto quello che
  serve.

## Licenza

Da decidere: il file `LICENSE` va aggiunto prima di pubblicare il repository.
Senza una licenza, chi legge il codice non ha il permesso legale di riusarlo.
