#!/bin/sh
# Doble clic: compila AlvidiNote y deja AlvidiNote.app junto a engine (al lado de data). Luego la abre.
# Si todo va bien, la ventana del Terminal se cierra sola; si falla, se queda abierta para ver el error.
ENGINE="$(cd "$(dirname "$0")" && pwd)"
DESTINO="$(dirname "$ENGINE")"
cd "$ENGINE"
if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Faltan las herramientas de desarrollo de Apple. Se abrirá el instalador: acéptalo y vuelve a hacer doble clic cuando termine."
  xcode-select --install
  exit 1
fi
mkdir -p build
if ./build.sh > build/ultimo-intento.txt 2>&1 && [ -x build/AlvidiNote.app/Contents/MacOS/AlvidiNote ]; then
  pkill -x AlvidiNote 2>/dev/null
  sleep 0.5
  rm -rf "$DESTINO/AlvidiNote.app"
  cp -R build/AlvidiNote.app "$DESTINO/"
  open "$DESTINO/AlvidiNote.app"
  # Cierra esta ventana del Terminal
  nohup sh -c 'sleep 1; osascript -e "tell application \"Terminal\" to close (every window whose name contains \"Compilar AlvidiNote\")"' >/dev/null 2>&1 &
  exit 0
else
  cat build/ultimo-intento.txt
  echo
  echo "No se ha podido compilar. Puedes cerrar esta ventana."
  exit 1
fi
