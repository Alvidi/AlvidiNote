#!/bin/sh
# Doble clic: compila una copia aparte, «AlvidiNote Medir», con páginas del mismo tamaño y forma que las tuyas pero
# con las letras cambiadas (build/medir/datos-base). Abre ella sola unas cuantas páginas varias veces, apunta cuánto
# tarda cada una en verse y mide en qué se le va el tiempo. Al acabar se cierra sola.
# No toca tu AlvidiNote, ni tus datos, ni la copia de pruebas.
#
# Si existe build/medir/fuentes-antes (una copia de Sources de antes de un cambio), mide también esa versión, para
# comparar con los mismos datos: diario-antes-sin-muestra.log frente a diario-ahora-sin-muestra.log.
# Con build/medir/solo-sin-muestra no muestrea (más rápido). La muestra va a build/medir/muestra.txt.
ENGINE="$(cd "$(dirname "$0")" && pwd)"
cd "$ENGINE"
D=build/medir
mkdir -p "$D"
EST="$D/estado.txt"
APP="$D/AlvidiNote Medir.app"
cerrar() { nohup sh -c 'sleep 1; osascript -e "tell application \"Terminal\" to close (every window whose name contains \"Medir abrir\")"' >/dev/null 2>&1 & }

# compilar CARPETA BINARIO: solo si ha cambiado algo desde la última vez.
compilar() {
  if [ ! -x "$2" ] || [ -n "$(find "$1" -name '*.swift' -newer "$2" | head -1)" ]; then
    echo "Compilando $1 $(date '+%H:%M:%S')" > "$EST"
    if ! xcrun swiftc -O -target arm64-apple-macosx14.0 -module-name AlvidiNote -module-cache-path build/cache \
        $(find "$1" -name '*.swift' | sort) -o "$2.nuevo" > "$D/compilacion.log" 2>&1; then
      echo "No compila $1 $(date '+%H:%M:%S')" > "$EST"
      grep -E "error:" "$D/compilacion.log" | head -20 >> "$EST"
      cerrar; exit 1
    fi
    mv -f "$2.nuevo" "$2"
  fi
}

# montar BINARIO: la app de medir con ese programa dentro.
montar() {
  pkill -f "AlvidiNote Medir.app/Contents/MacOS/AlvidiNote" 2>/dev/null && sleep 1
  rm -rf "$APP"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  cp "$1" "$APP/Contents/MacOS/AlvidiNote"
  cp Resources/Info.plist "$APP/Contents/Info.plist"
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  PL="$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.alvidinote.medir" "$PL"
  /usr/libexec/PlistBuddy -c "Set :CFBundleName AlvidiNote Medir" "$PL"
  /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName AlvidiNote Medir" "$PL" 2>/dev/null
  /usr/libexec/PlistBuddy -c "Add :AlvidiNotePruebas bool true" "$PL"
  codesign --force --sign "AlvidiNote Local" --identifier com.alvidinote.medir "$APP" >/dev/null 2>&1 \
    || codesign --force --sign - --identifier com.alvidinote.medir "$APP" >/dev/null 2>&1
}

# medir NOMBRE con|sin: cada medida empieza con los mismos datos.
medir() {
  pkill -f "AlvidiNote Medir.app/Contents/MacOS/AlvidiNote" 2>/dev/null && sleep 1
  rm -rf "$D/datos de prueba"
  cp -R "$D/datos-base" "$D/datos de prueba"
  [ -f "$D/paginas-a-medir.txt" ] && cp "$D/paginas-a-medir.txt" "$D/datos de prueba/.medir-paginas"
  echo "Midiendo $1 ($2 muestra) $(date '+%H:%M:%S')" > "$EST"
  open -g -n "$APP" --args -medirAbrir YES
  sleep 2
  PID=$(pgrep -f "AlvidiNote Medir.app/Contents/MacOS/AlvidiNote" | head -1)
  if [ -n "$PID" ]; then
    if [ "$2" = con ]; then
      sample "$PID" 60 1 -mayDie -file "$D/muestra.txt" >/dev/null 2>&1
    else
      i=0; while kill -0 "$PID" 2>/dev/null && [ $i -lt 120 ]; do sleep 1; i=$((i+1)); done
    fi
  fi
  # Por si no se ha cerrado sola.
  pkill -f "AlvidiNote Medir.app/Contents/MacOS/AlvidiNote" 2>/dev/null
  cp "$D/datos de prueba/.diario/actividad.log" "$D/diario-$1-$2-muestra.log" 2>/dev/null
}

compilar Sources "$D/AlvidiNote-arm64"
[ -d "$D/fuentes-antes" ] && compilar "$D/fuentes-antes" "$D/AlvidiNote-antes"
if [ -d "$D/fuentes-antes" ]; then montar "$D/AlvidiNote-antes"; medir antes sin; fi
montar "$D/AlvidiNote-arm64"
medir ahora sin
[ -f "$D/solo-sin-muestra" ] || medir ahora con
echo "Hecho $(date '+%H:%M:%S')" > "$EST"
cerrar
exit 0
