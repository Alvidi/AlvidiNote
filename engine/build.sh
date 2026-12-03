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

# Firma. En tu Mac se usa siempre el mismo certificado propio («AlvidiNote Local», guardado en tu llavero):
# así macOS reconoce la app de una compilación a otra y no vuelve a pedir los permisos cada vez.
IDENT="AlvidiNote Local"
have_identity() { security find-identity -p codesigning 2>/dev/null | grep -q "$IDENT"; }
make_identity() {
  T="$(mktemp -d)"
  cat > "$T/c.cnf" <<CNF
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$IDENT
[ext]
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
basicConstraints=critical,CA:false
CNF
  OK=1
  if /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$T/c.cnf" -keyout "$T/k.pem" -out "$T/c.pem" >> "$LOG" 2>&1; then
    if /usr/bin/openssl pkcs12 -export -inkey "$T/k.pem" -in "$T/c.pem" -name "$IDENT" -out "$T/c.p12" -passout pass:alvidinote >> "$LOG" 2>&1; then
      if security import "$T/c.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P alvidinote -T /usr/bin/codesign >> "$LOG" 2>&1; then OK=0; fi
    fi
  fi
  rm -rf "$T"
  return $OK
}
SIGNED=""
# En GitHub (o cualquier servidor de compilación) no hay llavero ni nadie que apruebe: ahí va la firma provisional.
if [ "${1:-}" != "--universal" ] && [ -z "${CI:-}" ]; then
  if have_identity || { make_identity && have_identity; }; then
    if codesign --force --sign "$IDENT" --identifier com.alvidinote.app "$APP" >> "$LOG" 2>&1; then SIGNED="$IDENT"; fi
  fi
fi
if [ -z "$SIGNED" ]; then
  codesign --force --sign - --identifier com.alvidinote.app "$APP" >> "$LOG" 2>&1
  echo "Firma: provisional (macOS volverá a pedir permisos)"
else
  echo "Firma: $SIGNED"
fi
echo "Listo: $APP"

if [ "${1:-}" = "--instalar" ]; then
  pkill -x AlvidiNote 2>/dev/null || true
  rm -rf /Applications/AlvidiNote.app
  cp -R "$APP" /Applications/AlvidiNote.app
  echo "Instalada en /Applications/AlvidiNote.app"
  open /Applications/AlvidiNote.app
fi
