#!/bin/sh
# Doble clic: compila y abre «AlvidiNote Pruebas», una copia con datos de ejemplo.
# NO toca tu AlvidiNote ni tus datos: tu app sigue abierta tal cual. Sirve para comprobar los cambios antes de dártelos.
# Cuando lo probado está bien, «Instalar lo probado.command» lo pasa a tu app sin volver a compilar.
ENGINE="$(cd "$(dirname "$0")" && pwd)"
cd "$ENGINE"
mkdir -p build
OUT=build/prueba.txt
# Si quedó una compilación anterior a medias (o atascada), se para antes de empezar otra.
pkill -f "module-name AlvidiNote" 2>/dev/null && sleep 1
echo "Compilando para probar…" > "$OUT"
cerrar() { nohup sh -c 'sleep 1; osascript -e "tell application \"Terminal\" to close (every window whose name contains \"Probar AlvidiNote\")"' >/dev/null 2>&1 & }
if ./build.sh > build/ultimo-intento.txt 2>&1 && [ -x build/AlvidiNote.app/Contents/MacOS/AlvidiNote ]; then
  # Pruebas automáticas (editor, datos y conector), sin abrir ventanas ni tocar tus datos.
  if build/AlvidiNote.app/Contents/MacOS/AlvidiNote pruebas > build/pruebas-editor.txt 2>&1; then
    echo "Pruebas: bien ($(grep -c '✓' build/pruebas-editor.txt))" >> "$OUT"
  else
    echo "Pruebas: FALLAN (ver build/pruebas-editor.txt); «Instalar lo probado» no instalará esto" >> "$OUT"
  fi
  COPIA="build/AlvidiNote Pruebas.app"
  pkill -f "AlvidiNote Pruebas.app/Contents/MacOS/AlvidiNote" 2>/dev/null
  sleep 0.5
  rm -rf "$COPIA"
  cp -R build/AlvidiNote.app "$COPIA"
  PL="$COPIA/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.alvidinote.pruebas" "$PL"
  /usr/libexec/PlistBuddy -c "Set :CFBundleName AlvidiNote Pruebas" "$PL"
  /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName AlvidiNote Pruebas" "$PL"
  /usr/libexec/PlistBuddy -c "Add :AlvidiNotePruebas bool true" "$PL"
  codesign --force --sign "AlvidiNote Local" --identifier com.alvidinote.pruebas "$COPIA" >/dev/null 2>&1 \
    || codesign --force --sign - --identifier com.alvidinote.pruebas "$COPIA" >/dev/null 2>&1
  # Datos de ejemplo recién puestos: cada prueba empieza igual.
  rm -rf "build/datos de prueba"
  cp -R Tests/ejemplo "build/datos de prueba"
  # Datos de prueba que solo están en este Mac (no van a GitHub): se ponen encima de los de ejemplo.
  [ -d Tests/local ] && cp -R Tests/local/. "build/datos de prueba/"
  open -g "$COPIA"
  echo "Lista para probar: $COPIA" >> "$OUT"
  cerrar
  exit 0
else
  echo "No compila (ver build/compilacion.log)" >> "$OUT"
  cat build/ultimo-intento.txt
  echo
  echo "No se ha podido compilar. Puedes cerrar esta ventana."
  exit 1
fi
