#!/bin/sh
# Doble clic: compila AlvidiNote y deja AlvidiNote.app junto a la carpeta engine (al lado de data). Luego la abre.
ENGINE="$(cd "$(dirname "$0")" && pwd)"
DESTINO="$(dirname "$ENGINE")"
cd "$ENGINE"
if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Faltan las herramientas de desarrollo de Apple. Se abrirá el instalador: acéptalo y vuelve a hacer doble clic cuando termine."
  xcode-select --install
  read -p "Pulsa Intro para cerrar" x
  exit 1
fi
mkdir -p build
if ./build.sh 2>&1 | tee build/ultimo-intento.txt && [ -x build/AlvidiNote.app/Contents/MacOS/AlvidiNote ]; then
  pkill -x AlvidiNote 2>/dev/null || true
  rm -rf "$DESTINO/AlvidiNote.app"
  cp -R build/AlvidiNote.app "$DESTINO/"
  echo "Listo: $DESTINO/AlvidiNote.app"
  open "$DESTINO/AlvidiNote.app"
fi
echo
read -p "Pulsa Intro para cerrar" x
