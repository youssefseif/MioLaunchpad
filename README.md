# MioLaunchpad

Un sostituto minimale, fluido e nativo per il Launchpad di macOS, sviluppato in Swift e AppKit invece del orrendo launchpad con spotlight dei nuovi sistemi operativi mac os 26+

## Caratteristiche
- **Separazione Smart**: Suddivide le app personali da quelle native di sistema.
- **Ordinamento per data**: Organizza le applicazioni in base alla data di aggiunta al sistema.
- **Griglia 7x8**: 56 icone per schermata con cambio pagina via swipe o frecce direzionali.
- **Ricerca istantanea**: Digita direttamente per filtrare i programmi installati.

## Integrazione Trackpad (Glide)
L'applicazione è configurata per essere aperta comodamente tramite gesture a 4 dita grazie all'utility open-source **Glide**. https://github.com/Vatsal057/Glide


## Sfondo: tre modalità e costo GPU

La modalità si sceglie con il default `backgroundMode` del bundle:

```sh
defaults write com.aristotle.miolaunchpad backgroundMode wallpaper   # default
defaults write com.aristotle.miolaunchpad backgroundMode glass       # vecchio blur live
defaults write com.aristotle.miolaunchpad backgroundMode solid       # gradiente scuro
```

- **wallpaper** (default): legge l'immagine del desktop di ogni schermo
  (`NSWorkspace.desktopImageURL` + `desktopImageOptions`), la scala come fa il
  sistema (riempi/adatta/stira/centro), la sfoca una volta sola con Core Image
  (`CIAffineClamp` + `CIGaussianBlur`), cuoce velo 18% e tinta nella stessa
  immagine e la mostra come layer opaco. La cache per schermo si ricostruisce
  solo se cambiano URL, data di modifica o dimensione in pixel.
- **glass**: il vecchio `NSVisualEffectView` (`.underWindowBackground`,
  `.behindWindow`), cioè blur live di tutto il desktop: ~62% di GPU e ~50% di
  CPU del WindowServer su M4 Pro (20 core GPU).
- **solid**: gradiente scuro opaco, nessun effetto.

Per i test si può forzare la modalità senza toccare i default:
`LAUNCHPAD_BACKGROUND_MODE=wallpaper ./CleanLaunchpad`.

Limite noto: in **wallpaper** lo sfondo è l'immagine del desktop, non uno
screenshot dal vivo: le finestre aperte dietro al launcher non vengono
sfocate, si vede solo il wallpaper sfocato.

## Preset TrackpadMapper

Nel repo c'è `extra/Configura-TrackpadMapper.command`: doppio click, salva un
backup delle impostazioni precedenti sul Desktop, **chiude** TrackpadMapper,
scrive i gesti per MioLaunchpad nelle sue preferenze (`com.trackpadmapper.app`)
e infine lo riapre. La chiusura serve perché TrackpadMapper riscrive le proprie
preferenze quando esce: scrivendole con l'app aperta il preset verrebbe perso.

Imposta:
- **Swipe ↓ 4 dita** e **Pinch chiudi 4/5 dita** → apre MioLaunchpad;
- **4 dita ↑** e **Pinch apri 4/5 dita** → chiude MioLaunchpad
  (`tell application "MioLaunchpad" to quit`);
- preset bordi: destra = brani, sinistra = libera;
- interruttore generale attivo.

Il percorso usato è `~/Desktop/MioLaunchpad.app`; se l'app sta altrove:

```sh
./extra/Configura-TrackpadMapper.command "/Applications/MioLaunchpad.app"
```

Serve TrackpadMapper installato in `/Applications` e i permessi Accessibilità
per i gesti a 4-5 dita.

## Crediti e Ringraziamenti
- Sviluppato e perfezionato con il supporto di **Anthropic Claude** e **Google Gemini**.
- Ringraziamento speciale al progetto open-source **Glide** per il supporto alle gesture del trackpad.
