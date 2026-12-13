# MioLaunchpad

Un sostituto del Launchpad di macOS, scritto in Swift e AppKit, senza
dipendenze esterne. Apri, scegli l'app, si chiude. Nel frattempo hai una
griglia che puoi riordinare, cartelle che crei trascinando un'icona sopra
un'altra, e la ricerca se inizi a digitare.

L'ho fatto perché il Launchpad che c'era prima mi stava stretto: volevo le
stesse cose ma con più controllo e senza il blur che mi mangiava la GPU.

## Come si presenta

![La griglia con le tue app](docs/screenshot-griglia.png)

La pagina delle tue app: 42 icone, 7 colonne per 6 righe.

![Una cartella aperta](docs/screenshot-cartella.png)

Una cartella aperta. Il pannello cresce dall'icona, e le icone dentro sono
alla stessa misura di quelle della griglia.

![La pagina delle app di sistema](docs/screenshot-app-di-sistema.png)

La pagina delle app di sistema, sopra il wallpaper sfocato.

## Come si usa

- **42 icone per pagina** (7 colonne per 6 righe). Cambi pagina con lo swipe,
  con le frecce ‹ › ai lati o con i pallini in basso.
- **Due gruppi separati**: le tue app e quelle di sistema, ognuno ordinato per
  data di aggiunta al Mac.
- **Cartelle**: trascini un'icona sopra un'altra e la cartella è fatta. Si apre
  con un click, si rinomina o si scioglie dal menu contestuale.
- **Riordino**: trascini le icone dove vuoi, e il layout resta anche dopo un
  riavvio.
- **Modifica layout**: tieni premuto ⌥ (o scegli "Modifica layout" col tasto
  destro). Le icone tremolano, compare la × per cestinare le app non di sistema.
- **Ricerca**: inizi a digitare e la griglia si filtra da sola. Esc prima
  cancella la ricerca, poi esce dal layout, poi chiude tutto.
- **Tastiera**: frecce per spostarti, Invio per aprire, Esc per uscire.
- **Multi-monitor**: si apre sullo schermo dove hai il puntatore.
- **Click e pressione lunga non sono la stessa cosa**: un click apre l'app e
  chiude subito il launchpad; se tieni premuto per spostare l'icona, la griglia
  resta aperta.

## Cosa serve

- macOS 13 o successivo.
- Gli Xcode Command Line Tools (`xcode-select --install`). Xcode intero non
  serve.

## Compilare e installare

```sh
git clone https://github.com/youssefseif/MioLaunchpad.git
cd MioLaunchpad
swift build -c release
```

Il binario finisce in `.build/release/CleanLaunchpad`.

SwiftPM tira fuori un eseguibile, non un'app con la sua icona. Se la vuoi nel
Finder, il bundle te lo costruisci in tre righe:

```sh
APP=~/Applications/MioLaunchpad.app
mkdir -p "$APP/Contents/MacOS"
cp .build/release/CleanLaunchpad "$APP/Contents/MacOS/MioLaunchpad"
codesign -s - -f "$APP"
open "$APP"
```

Il bundle id è `com.aristotle.miolaunchpad`. Se lo cambi, perdi le
impostazioni già salvate, perché i default sono legati a quel nome.

L'ordine delle icone e le cartelle stanno in `~/.classic_launchpad_state.json`.

## Lo sfondo e quanto costa

Lo sfondo ha tre modalità. La scegli con un default del bundle:

```sh
defaults write com.aristotle.miolaunchpad backgroundMode wallpaper   # default
defaults write com.aristotle.miolaunchpad backgroundMode glass       # blur dal vivo
defaults write com.aristotle.miolaunchpad backgroundMode solid       # gradiente scuro
```

**wallpaper** è quella predefinita. Prende l'immagine del desktop di ogni
schermo (`NSWorkspace.desktopImageURL` e `desktopImageOptions`), la scala come
fa il sistema (riempi, adatta, stira, centro), la sfoca una volta sola con Core
Image (`CIAffineClamp` più `CIGaussianBlur`), ci cuoce dentro un velo scuro al
18% e la tinta, e la mostra come un layer opaco. La copia sfocata resta in cache
per schermo e si rifà solo se cambiano il percorso, la data di modifica o la
dimensione in pixel del wallpaper.

**glass** è la strada vecchia: un `NSVisualEffectView` (`.underWindowBackground`,
`.behindWindow`), cioè blur dal vivo di tutto il desktop. Funziona, ma costa
caro, ed è rimasta solo come ripiego.

**solid** è un gradiente scuro, niente effetti.

Puoi provare una modalità senza cambiare i default:
`LAUNCHPAD_BACKGROUND_MODE=wallpaper ./CleanLaunchpad`.

Il difetto di **wallpaper** va detto chiaro: lo sfondo è l'immagine del
desktop, non una copia dal vivo. Le finestre aperte dietro non le vedi
sfocate, vedi il wallpaper sfocato.

## Quanto pesa

Numeri misurati sul mio Mac, un M4 Pro da 20 core GPU, con il launchpad aperto
e fermo:

| Voce | Valore |
| --- | --- |
| Binario | 664 KB sul disco, 672 KB il bundle completo |
| Memoria | circa 130 MB di footprint fisico, picco 238 MB al primo disegno |
| CPU dell'app da fermo | 0% |
| GPU in wallpaper | 0–0,6% (picco 6%) |
| GPU in glass | 61–63% (picco 66%) |
| GPU in solid | 0–0,5% (picco 12%) |
| GPU nel momento dell'apertura | 38–44% per meno di mezzo secondo |
| CPU del WindowServer | 5–8% in wallpaper, circa 50% in glass |

Ho letto `Device Utilization %` da `ioreg` ogni mezzo secondo per 20 secondi,
tre cicli per ogni modalità. Gli fps veri dell'animazione non li ho misurati.

Tradotto: 130 MB e mezzo mega di binario sono nella norma per un'app AppKit che
tiene in memoria le icone di un centinaio di app e una copia sfocata del
wallpaper a risoluzione piena. Il numero da tenere d'occhio non è la memoria, è
la GPU. Per questo il default non è più glass.

## I gesti del trackpad

I gesti a 4 e 5 dita non sono in questa app: passano da **TrackpadMapper**, un
programma separato che qui non è incluso. Nel repo c'è
`extra/Configura-TrackpadMapper.command`, uno script che gli scrive dentro la
configurazione dei gesti.

Doppio click sullo script e succede questo:

1. salva un backup delle impostazioni attuali sul Desktop;
2. chiude TrackpadMapper (l'app riscrive le sue preferenze quando esce: se
   scrivi con l'app aperta, il preset si perde all'uscita);
3. scrive il preset nel dominio `com.trackpadmapper.app`;
4. riapre TrackpadMapper.

Il preset mette:

- swipe in basso a 4 dita o pinch verso l'interno con 4 o 5 dita: apre
  MioLaunchpad;
- swipe in alto a 4 dita o pinch verso l'esterno: chiude MioLaunchpad
  (`tell application "MioLaunchpad" to quit`);
- bordo destro per i brani, bordo sinistro libero;
- interruttore generale acceso.

Il percorso di default è `~/Desktop/MioLaunchpad.app`. Se l'app sta altrove,
glielo passi come argomento:

```sh
./extra/Configura-TrackpadMapper.command "/Applications/MioLaunchpad.app"
```

TrackpadMapper deve stare in `/Applications` e avere il permesso Accessibilità,
altrimenti i gesti non partono.

## Cose che non vanno

- In modalità **wallpaper** le finestre dietro non vengono sfocate.
- Non c'è un installer firmato: il bundle te lo costruisci tu e macOS può
  chiedere conferma al primo avvio.
- Se un'app non compare nella griglia, quasi sempre sta fuori da `/Applications`
  o dentro una sottocartella che non guardo.
- Questa app non tocca il Launchpad di sistema: quello resta dov'è.

## Come è nato

L'ho scritto io, ma non ho scritto il codice. Ho usato **Freebuff** con
l'assistente AI (modello DeepSeek V4): io dicevo cosa fare, l'assistente
scriveva, io provavo l'app e rimandavo indietro i pezzi che non mi piacevano.
Ogni funzione di questa app l'ho provata sul mio Mac, comprese le misure di GPU
e memoria che trovi sopra. Il codice non l'ho mai toccato con le mie mani.

Detto questo, il progetto è mio: le decisioni su cosa entra e cosa no, le prove,
gli errori trovati e le richieste di rifare un pezzo sono tutti miei. Se trovi
qualcosa da migliorare, apri una issue o manda una pull request: sono
suggerimenti ben accetti, poi decido io cosa entra.

Nessun codice, font o immagine di terzi: solo framework di sistema (AppKit,
QuartzCore, Core Image). L'aspetto si ispira al Launchpad di macOS, ma non
contiene niente di Apple: le icone sono quelle delle app già installate sul Mac.
TrackpadMapper, nominato sopra, è di altri autori e qui non è ridistribuito.

## Licenza

MIT. Il testo completo sta nel file [LICENSE](LICENSE). Puoi usare, modificare e
ridistribuire il codice, anche in progetti commerciali, tenendo il mio copyright
e la licenza insieme al codice.
