#!/bin/sh
# Doble clic: pasa a tu AlvidiNote lo último que se compiló con «Probar AlvidiNote.command», sin volver a compilar.
# Cierra tu app, la cambia por la nueva y la vuelve a abrir.
ENGINE="$(cd "$(dirname "$0")" && pwd)"
DESTINO="$(dirname "$ENGINE")"
cd "$ENGINE"
mkdir -p build
if [ -x build/AlvidiNote.app/Contents/MacOS/AlvidiNote ]; then
  pkill -x AlvidiNote 2>/dev/null
  sleep 0.5
  rm -rf "$DESTINO/AlvidiNote.app"
  cp -R build/AlvidiNote.app "$DESTINO/"
  open "$DESTINO/AlvidiNote.app"
  echo "Instalada: $(date '+%H:%M:%S')" > build/instalar.txt
  nohup sh -c 'sleep 1; osascript -e "tell application \"Terminal\" to close (every window whose name contains \"Instalar lo probado\")"' >/dev/null 2>&1 &
  exit 0
else
  echo "No hay nada compilado que instalar" > build/instalar.txt
  echo "No hay nada compilado. Haz antes doble clic en «Probar AlvidiNote.command»."
  exit 1
fi
