#!/bin/sh
# Doble clic: pasa a tu AlvidiNote lo último que se compiló con «Probar AlvidiNote.command», sin volver a compilar.
# Cierra tu app (como con ⌘Q, guardando lo pendiente), la cambia por la nueva y la vuelve a abrir.
# Calendario, Prensa e Inversiones aparte y los conectores de los asistentes no se cierran.
ENGINE="$(cd "$(dirname "$0")" && pwd)"
DESTINO="$(dirname "$ENGINE")"
APP="$DESTINO/AlvidiNote.app/Contents/MacOS/AlvidiNote"
cd "$ENGINE"
mkdir -p build

# Los procesos de tu AlvidiNote, sin contar los conectores de los asistentes («AlvidiNote mcp»).
abiertas() {
  ps -axo pid=,args= | awk -v app="$APP" '{
    pid = $1; line = $0; sub(/^[ \t]*[0-9]+[ \t]+/, "", line)
    if (index(line, app) == 1) { rest = substr(line, length(app) + 1); if (rest !~ /^ mcp/) print pid }
  }'
}

if [ -x build/AlvidiNote.app/Contents/MacOS/AlvidiNote ]; then
  PIDS="$(abiertas)"
  if [ -n "$PIDS" ]; then
    # Se le pide que se cierre (como ⌘Q). Si en 10 segundos no lo ha hecho, se cierra a la fuerza.
    kill -TERM $PIDS 2>/dev/null
    i=0
    while [ -n "$(abiertas)" ] && [ $i -lt 50 ]; do sleep 0.2; i=$((i + 1)); done
    RESTO="$(abiertas)"
    [ -n "$RESTO" ] && kill -9 $RESTO 2>/dev/null && sleep 0.5
  fi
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
