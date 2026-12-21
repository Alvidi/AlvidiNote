#!/bin/sh
# Doble clic: vuelve a poner la AlvidiNote que tenías antes de la última instalación.
# «Instalar lo probado.command» guarda cada vez la app que quita, comprimida, en engine/build/apps anteriores.
# La que tienes ahora tampoco se pierde: se guarda igual, así que si lo vuelves a abrir, vuelves a la de después.
# Tus datos no se tocan: solo cambia el programa. Cierra tu app (como con ⌘Q) y la vuelve a abrir.
ENGINE="$(cd "$(dirname "$0")" && pwd)"
DESTINO="$(dirname "$ENGINE")"
APP="$DESTINO/AlvidiNote.app/Contents/MacOS/AlvidiNote"
cd "$ENGINE"
mkdir -p build
OUT=build/instalar.txt
GUARDADAS="build/apps anteriores"

# Los procesos de tu AlvidiNote, sin contar los conectores de los asistentes («AlvidiNote mcp»).
abiertas() {
  ps -axo pid=,args= | awk -v app="$APP" '{
    pid = $1; line = $0; sub(/^[ \t]*[0-9]+[ \t]+/, "", line)
    if (index(line, app) == 1) { rest = substr(line, length(app) + 1); if (rest !~ /^ mcp/) print pid }
  }'
}

no_volver() {
  echo "No se ha vuelto a la anterior ($(date '+%H:%M:%S')): $1" > "$OUT"
  echo
  echo "$1"
  echo "Tu AlvidiNote no se ha tocado. Puedes cerrar esta ventana."
  rm -rf build/recuperando
  exit 1
}

ANTERIOR="$(ls -1 "$GUARDADAS"/AlvidiNote\ *.zip 2>/dev/null | sort | tail -1)"
[ -n "$ANTERIOR" ] || no_volver "Todavía no hay ninguna app anterior guardada."

# Antes de cerrar nada se comprueba que la guardada está entera.
rm -rf build/recuperando
mkdir -p build/recuperando
ditto -x -k "$ANTERIOR" build/recuperando 2>/dev/null && [ -x build/recuperando/AlvidiNote.app/Contents/MacOS/AlvidiNote ] \
  || no_volver "La app guardada («$ANTERIOR») no se puede abrir."
codesign --verify build/recuperando/AlvidiNote.app >/dev/null 2>&1 || no_volver "La app guardada («$ANTERIOR») está incompleta."

# Se le pide a tu app que se cierre (como ⌘Q). Si en 10 segundos no lo ha hecho, se cierra a la fuerza.
PIDS="$(abiertas)"
if [ -n "$PIDS" ]; then
  kill -TERM $PIDS 2>/dev/null
  i=0
  while [ -n "$(abiertas)" ] && [ $i -lt 50 ]; do sleep 0.2; i=$((i + 1)); done
  RESTO="$(abiertas)"
  [ -n "$RESTO" ] && kill -9 $RESTO 2>/dev/null && sleep 0.5
fi

# La de ahora se guarda también, comprimida, antes de quitarla.
AHORA=""
if [ -d "$DESTINO/AlvidiNote.app" ]; then
  AHORA="$GUARDADAS/AlvidiNote $(date '+%Y-%m-%d %H.%M.%S').zip"
  if ! ditto -c -k --keepParent "$DESTINO/AlvidiNote.app" "$AHORA" || [ ! -s "$AHORA" ]; then
    rm -f "$AHORA"
    open "$DESTINO/AlvidiNote.app"
    no_volver "No se ha podido guardar la app de ahora, así que no se cambia."
  fi
  rm -rf "$DESTINO/AlvidiNote.app"
fi
if ! ditto build/recuperando/AlvidiNote.app "$DESTINO/AlvidiNote.app"; then
  rm -rf "$DESTINO/AlvidiNote.app"
  [ -n "$AHORA" ] && ditto -x -k "$AHORA" "$DESTINO"
  open "$DESTINO/AlvidiNote.app"
  rm -rf build/recuperando
  echo "No se ha vuelto a la anterior ($(date '+%H:%M:%S')): no se pudo copiar; sigue la de antes" > "$OUT"
  echo "No se ha podido poner la anterior. Tu app de antes vuelve a estar en su sitio."
  exit 1
fi
# Ya está puesta: no se guarda dos veces.
rm -f "$ANTERIOR"
rm -rf build/recuperando
open "$DESTINO/AlvidiNote.app"
echo "Vuelta a la anterior: $(date '+%H:%M:%S') (la de antes de volver queda en engine/$AHORA)" > "$OUT"
nohup sh -c 'sleep 1; osascript -e "tell application \"Terminal\" to close (every window whose name contains \"Volver a la app anterior\")"' >/dev/null 2>&1 &
exit 0
