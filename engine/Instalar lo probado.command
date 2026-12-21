#!/bin/sh
# Doble clic: pasa a tu AlvidiNote lo último que se compiló con «Probar AlvidiNote.command», sin volver a compilar.
# Antes de tocar nada pasa las pruebas automáticas a esa compilación: si alguna falla, tu app se queda como está.
# Tu app de ahora no se borra: se guarda comprimida en engine/build/apps anteriores (las 5 últimas) y
# «Volver a la app anterior.command» la vuelve a poner.
# Cierra tu app (como con ⌘Q, guardando lo pendiente), la cambia por la nueva y la vuelve a abrir.
# Calendario, Prensa e Inversiones aparte y los conectores de los asistentes no se cierran.
#
# Con «--dejar-abierta» no cierra nada: cambia el programa por
# debajo y tu app, si está abierta, sigue con la versión de antes y saca una franja amarilla con «Reiniciar».
ENGINE="$(cd "$(dirname "$0")" && pwd)"
DESTINO="$(dirname "$ENGINE")"
APP="$DESTINO/AlvidiNote.app/Contents/MacOS/AlvidiNote"
cd "$ENGINE"
mkdir -p build
OUT=build/instalar.txt
NUEVA=build/instalando/AlvidiNote.app
GUARDADAS="build/apps anteriores"
# La nueva se prepara junto a la de ahora (oculta) para cambiar una por otra de golpe, sin un rato sin app.
LISTA="$DESTINO/.AlvidiNote nueva.app"
VIEJA="$DESTINO/.AlvidiNote vieja.app"
CANDADO=build/.instalando
DEJAR_ABIERTA=""
[ "${1:-}" = "--dejar-abierta" ] && DEJAR_ABIERTA=1

# Los procesos de tu AlvidiNote, sin contar los conectores de los asistentes («AlvidiNote mcp»).
abiertas() {
  ps -axo pid=,args= | awk -v app="$APP" '{
    pid = $1; line = $0; sub(/^[ \t]*[0-9]+[ \t]+/, "", line)
    if (index(line, app) == 1) { rest = substr(line, length(app) + 1); if (rest !~ /^ mcp/) print pid }
  }'
}

# Si algo falla antes de cambiar nada: se dice por qué, tu app sigue igual y la ventana se queda abierta para leerlo.
no_instalar() {
  echo "No instalada ($(date '+%H:%M:%S')): $1" > "$OUT"
  echo
  echo "$1"
  echo "Tu AlvidiNote no se ha tocado. Puedes cerrar esta ventana."
  rm -rf build/instalando "$LISTA"
  exit 1
}

# Una sola instalación a la vez (dos que acaban a la vez no se pisan). Un candado de hace más de
# 15 minutos es de una instalación que se cortó: se quita.
if ! mkdir "$CANDADO" 2>/dev/null; then
  if [ -n "$(find "$CANDADO" -maxdepth 0 -mmin +15 2>/dev/null)" ]; then
    rm -rf "$CANDADO"
    mkdir "$CANDADO" 2>/dev/null
  else
    echo "No instalada ($(date '+%H:%M:%S')): ya hay otra instalación en marcha" > "$OUT"
    echo "Ya hay otra instalación en marcha. Espera a que acabe y vuelve a intentarlo."
    exit 1
  fi
fi
trap 'rm -rf "$CANDADO"' EXIT

[ -x build/AlvidiNote.app/Contents/MacOS/AlvidiNote ] || no_instalar "No hay nada compilado. Haz antes doble clic en «Probar AlvidiNote.command»."
# A medio compilar la app está incompleta: se espera a que «Probar» acabe.
pgrep -f "module-name AlvidiNote " >/dev/null 2>&1 && no_instalar "Se está compilando ahora mismo. Espera a que acabe «Probar AlvidiNote.command» y vuelve a intentarlo."

# Se trabaja sobre una copia aparte: así nada que se compile entretanto puede colarse a medias.
rm -rf build/instalando
mkdir -p build/instalando
ditto build/AlvidiNote.app "$NUEVA" || no_instalar "No se ha podido preparar la copia para instalar."
codesign --verify "$NUEVA" >/dev/null 2>&1 || no_instalar "La app compilada está incompleta o mal firmada. Vuelve a pasar «Probar AlvidiNote.command»."

# Las pruebas, a esa misma copia (tres minutos como mucho). Trabajan en una carpeta temporal: no tocan tus datos.
echo "Pasando las pruebas a lo compilado…"
"$NUEVA/Contents/MacOS/AlvidiNote" pruebas > build/pruebas-instalar.txt 2>&1 &
PRUEBAS=$!
i=0
while kill -0 $PRUEBAS 2>/dev/null && [ $i -lt 900 ]; do sleep 0.2; i=$((i + 1)); done
if kill -0 $PRUEBAS 2>/dev/null; then
  kill -9 $PRUEBAS 2>/dev/null
  no_instalar "Las pruebas no terminan (ver engine/build/pruebas-instalar.txt): no se instala."
fi
wait $PRUEBAS
if [ $? -ne 0 ]; then
  grep "✗" build/pruebas-instalar.txt | head -20
  no_instalar "Fallan pruebas (ver engine/build/pruebas-instalar.txt): no se instala."
fi
BIEN="$(grep -c '✓' build/pruebas-instalar.txt)"

# La nueva, ya copiada en su carpeta, lista para el cambio.
rm -rf "$LISTA" "$VIEJA"
ditto "$NUEVA" "$LISTA" && codesign --verify "$LISTA" >/dev/null 2>&1 || no_instalar "No se ha podido copiar la app nueva a su sitio."

# Se le pide a tu app que se cierre (como ⌘Q). Si en 10 segundos no lo ha hecho, se cierra a la fuerza.
# Con «--dejar-abierta» no: sigue abierta con la versión de antes hasta que se reinicie.
if [ -z "$DEJAR_ABIERTA" ]; then
  PIDS="$(abiertas)"
  if [ -n "$PIDS" ]; then
    kill -TERM $PIDS 2>/dev/null
    i=0
    while [ -n "$(abiertas)" ] && [ $i -lt 50 ]; do sleep 0.2; i=$((i + 1)); done
    RESTO="$(abiertas)"
    [ -n "$RESTO" ] && kill -9 $RESTO 2>/dev/null && sleep 0.5
  fi
fi
abrir() { [ -z "$DEJAR_ABIERTA" ] && open "$DESTINO/AlvidiNote.app"; }

# Tu app de ahora se guarda comprimida antes de quitarla (así no se puede abrir por error desde ahí).
mkdir -p "$GUARDADAS"
GUARDADA=""
if [ -d "$DESTINO/AlvidiNote.app" ]; then
  GUARDADA="$GUARDADAS/AlvidiNote $(date '+%Y-%m-%d %H.%M.%S').zip"
  if ! ditto -c -k --keepParent "$DESTINO/AlvidiNote.app" "$GUARDADA" || [ ! -s "$GUARDADA" ]; then
    rm -f "$GUARDADA"
    abrir
    no_instalar "No se ha podido guardar tu app de ahora, así que no se cambia por la nueva."
  fi
  mv "$DESTINO/AlvidiNote.app" "$VIEJA" || { abrir; no_instalar "No se ha podido apartar tu app de ahora."; }
fi
if ! mv "$LISTA" "$DESTINO/AlvidiNote.app"; then
  # Algo ha ido mal al cambiarla: vuelve la de antes, tal cual estaba.
  rm -rf "$DESTINO/AlvidiNote.app"
  [ -d "$VIEJA" ] && mv "$VIEJA" "$DESTINO/AlvidiNote.app"
  abrir
  rm -rf build/instalando "$LISTA"
  echo "No instalada ($(date '+%H:%M:%S')): no se pudo poner la nueva; sigue la de antes" > "$OUT"
  echo "No se ha podido poner la app nueva. Tu app de antes sigue en su sitio."
  exit 1
fi
rm -rf "$VIEJA" build/instalando
abrir
# De las guardadas se quedan las 5 últimas.
ls -1 "$GUARDADAS"/AlvidiNote\ *.zip 2>/dev/null | sort -r | tail -n +6 | while IFS= read -r vieja; do rm -f "$vieja"; done
if [ -n "$DEJAR_ABIERTA" ]; then
  if [ -n "$(abiertas)" ]; then AVISO="tu app abierta avisa para reiniciar"; else AVISO="sale la nueva al abrirla"; fi
  echo "Instalada sin cerrar: $(date '+%H:%M:%S') ($BIEN pruebas bien; $AVISO${GUARDADA:+; la anterior queda en engine/$GUARDADA})" > "$OUT"
  cat "$OUT"
  exit 0
fi
echo "Instalada: $(date '+%H:%M:%S') ($BIEN pruebas bien${GUARDADA:+; la anterior queda en engine/$GUARDADA})" > "$OUT"
nohup sh -c 'sleep 1; osascript -e "tell application \"Terminal\" to close (every window whose name contains \"Instalar lo probado\")"' >/dev/null 2>&1 &
exit 0
