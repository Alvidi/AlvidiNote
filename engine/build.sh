#!/bin/sh
# Compila AlvidiNote.app. Necesita las herramientas de desarrollo de Apple (xcode-select --install).
#   ./build.sh             → crea build/AlvidiNote.app
#   ./build.sh --instalar  → además la copia a /Applications
#   ./build.sh --universal → Apple Silicon + Intel (lo usa GitHub para publicar)
set -eu
cd "$(dirname "$0")"
APP=build/AlvidiNote.app
LOG=build/compilacion.log
mkdir -p build
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

ARCHS="$(uname -m)"
[ "${1:-}" = "--universal" ] && ARCHS="arm64 x86_64"
: > "$LOG"
BINS=""
for ARCH in $ARCHS; do
  echo "Compilando AlvidiNote ($ARCH)…"
  if ! xcrun swiftc -O \
      -target "$ARCH-apple-macosx14.0" \
      -module-name AlvidiNote \
      -module-cache-path build/cache \
      $(find Sources -name '*.swift' | sort) \
      -o "build/AlvidiNote-$ARCH" >> "$LOG" 2>&1; then
    grep -E "error:" "$LOG" | head -30
    echo "La compilación ha fallado. Detalles en $LOG"
    exit 1
  fi
  BINS="$BINS build/AlvidiNote-$ARCH"
done
lipo -create $BINS -output "$APP/Contents/MacOS/AlvidiNote"

cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - --identifier com.alvidinote.app "$APP" >> "$LOG" 2>&1
echo "Listo: $APP"

if [ "${1:-}" = "--instalar" ]; then
  pkill -x AlvidiNote 2>/dev/null || true
  rm -rf /Applications/AlvidiNote.app
  cp -R "$APP" /Applications/AlvidiNote.app
  echo "Instalada en /Applications/AlvidiNote.app"
  open /Applications/AlvidiNote.app
fi
