#!/bin/bash
# Preset "Launchpad" per TrackpadMapper.
#
# Scrive nelle preferenze di TrackpadMapper i 6 gesti che aprono e chiudono
# MioLaunchpad, più i due preset bordi e l'interruttore generale.
#
# Uso: doppio click, oppure
#   ./Configura-TrackpadMapper.command ["/percorso/MioLaunchpad.app"]
#
# Non tocca nulla di MioLaunchpad: agisce solo sul dominio
# com.trackpadmapper.app, dopo aver salvato un backup sul Desktop.

set -euo pipefail

DOMAIN="com.trackpadmapper.app"
APP_PATH="${1:-$HOME/Desktop/MioLaunchpad.app}"
[ -d "$APP_PATH" ] || APP_PATH="/Applications/MioLaunchpad.app"

if [ ! -d /Applications/TrackpadMapper.app ]; then
  echo "TrackpadMapper non è in /Applications."
  echo "Installalo, poi rilancia questo file."
  exit 1
fi

if [ ! -d "$APP_PATH" ]; then
  echo "Non trovo MioLaunchpad.app."
  echo "Passa il percorso: ./Configura-TrackpadMapper.command \"/percorso/MioLaunchpad.app\""
  exit 1
fi

echo "MioLaunchpad: $APP_PATH"

# TrackpadMapper riscrive le sue preferenze quando esce: va chiuso PRIMA di
# scriverle, altrimenti all'uscita sovrascrive il preset.
quit_mapper() {
  pgrep -x TrackpadMapper >/dev/null 2>&1 || return 0
  echo "Chiudo TrackpadMapper..."
  osascript -e 'tell application "TrackpadMapper" to quit' >/dev/null 2>&1 &
  local op=$!
  for _ in $(seq 1 12); do            # al massimo ~3 s
    pgrep -x TrackpadMapper >/dev/null 2>&1 || break
    kill -0 "$op" 2>/dev/null || break
    sleep 0.25
  done
  kill "$op" 2>/dev/null || true
  # Ripiego se il quit gentile non è arrivato (permessi Apple Events).
  if pgrep -x TrackpadMapper >/dev/null 2>&1; then
    kill $(pgrep -x TrackpadMapper) 2>/dev/null || true
    for _ in $(seq 1 20); do
      pgrep -x TrackpadMapper >/dev/null 2>&1 || break
      sleep 0.25
    done
  fi
  if pgrep -x TrackpadMapper >/dev/null 2>&1; then
    echo "TrackpadMapper non si chiude: chiudilo a mano e rilancia il preset."
    exit 1
  fi
}

# Backup e chiusura: il backup va preso prima, con l'app ancora com'era.

# Backup delle impostazioni attuali: si può sempre tornare indietro con
#   defaults import com.trackpadmapper.app <backup>.plist
BACKUP="$HOME/Desktop/TrackpadMapper-backup-$(date +%Y%m%d-%H%M%S).plist"
if defaults export "$DOMAIN" "$BACKUP" 2>/dev/null; then
  echo "Backup: $BACKUP"
else
  rm -f "$BACKUP"
  echo "Nessuna impostazione precedente da salvare."
fi

quit_mapper

# Interruttore generale e preset (bordi: dx = brani, sx = libera).
defaults write "$DOMAIN" trackpadmapper.master.v1 -bool true
defaults write "$DOMAIN" trackpadmapper.edgepreset.v1 -bool true
defaults write "$DOMAIN" trackpadmapper.launchpadpreset.v1 -bool true
defaults write "$DOMAIN" trackpadmapper.launchpadpreset.v2 -bool true
defaults write "$DOMAIN" trackpadmapper.release.v1 -data 7b7d   # "{}"

# Interruttori legacy per singolo gesto: spenti, come nel preset originale.
ENABLED=(scroll_2f tap_2f tap_3f tap_4f tap_5f click_3f click_4f click_5f
         force_touch smart_zoom rotate_cw rotate_ccw pinch_in pinch_out
         pinch_in_3f pinch_out_3f pinch_in_4f pinch_out_4f pinch_in_5f pinch_out_5f
         swipe_up_2f swipe_down_2f swipe_left_2f swipe_right_2f
         swipe_up_3f swipe_down_3f swipe_left_3f swipe_right_3f
         swipe_up_4f swipe_down_4f swipe_left_4f swipe_right_4f
         tiptap_3f tiptap_left_2f tiptap_right_2f)
defaults delete "$DOMAIN" trackpadmapper.enabled.v1 2>/dev/null || true
for k in "${ENABLED[@]}"; do
  defaults write "$DOMAIN" trackpadmapper.enabled.v1 -dict-add "$k" -bool false
done

# I 6 gesti.
TRIGGERS=$(cat <<'JSON'
[
 {"beginAmount":25,"maxRate":60,"enabled":true,"customName":"",
  "action":{"type":"🚀 Apri app…","value":"__APP__"},
  "id":"E9B95818-F70A-49F1-BD42-3C091DFD707D","fullRange":300,"axis":"auto",
  "gestureId":"swipe_down_4f","invertDirection":false},
 {"beginAmount":25,"maxRate":60,"enabled":true,"customName":"4 dita ↑ → chiudi MioLaunchpad",
  "action":{"type":"🍎 AppleScript…","value":"tell application \"MioLaunchpad\" to quit"},
  "id":"4A7C6631-C995-4E70-98AE-BDACA7177CEC","fullRange":300,"axis":"auto",
  "gestureId":"swipe_up_4f","invertDirection":false},
 {"beginAmount":25,"maxRate":60,"enabled":true,"customName":"",
  "action":{"type":"🍎 AppleScript…","value":"tell application \"MioLaunchpad\" to quit"},
  "id":"CDE7468F-AA24-4A0A-8700-3C83B2EB43E7","fullRange":300,"axis":"auto",
  "gestureId":"pinch_out_4f","invertDirection":false},
 {"beginAmount":25,"maxRate":60,"enabled":true,"customName":"",
  "action":{"type":"🚀 Apri app…","value":"__APP__"},
  "id":"DC15ABD1-78DA-4218-84E1-077A02C5FE25","fullRange":300,"axis":"auto",
  "gestureId":"pinch_in_4f","invertDirection":false},
 {"beginAmount":25,"maxRate":60,"enabled":true,"customName":"",
  "action":{"type":"🚀 Apri app…","value":"__APP__"},
  "id":"59382936-1AB9-4A4F-8BEA-DD29C9502866","fullRange":300,"axis":"auto",
  "gestureId":"pinch_in_5f","invertDirection":false},
 {"beginAmount":25,"maxRate":60,"enabled":true,"customName":"",
  "action":{"type":"🍎 AppleScript…","value":"tell application \"MioLaunchpad\" to quit"},
  "id":"7655D6FA-1BE9-49A4-B6A3-8593E1B6A83A","fullRange":300,"axis":"auto",
  "gestureId":"pinch_out_5f","invertDirection":false}
]
JSON
)
TRIGGERS=${TRIGGERS//__APP__/$APP_PATH}

hex_of() { printf '%s' "$1" | xxd -p | tr -d '\n'; }
defaults write "$DOMAIN" trackpadmapper.triggers.v2 -data "$(hex_of "$TRIGGERS")"

# Riapri: legge le preferenze appena scritte.
open -a TrackpadMapper

echo
echo "Preset applicato:"
echo "  Swipe ↓ 4 dita / Pinch chiudi 4-5 dita → apre MioLaunchpad"
echo "  4 dita ↑ / Pinch apri 4-5 dita        → chiude MioLaunchpad"
echo "  Bordi: destra = brani, sinistra = libera"
echo
echo "In TrackpadMapper controlla che 'Mappatura ATTIVA' e 'Multitouch globale'"
echo "siano verdi; se i gesti non partono, concedi l'Accessibilità e premi"
echo "'Riferifica permessi'."
