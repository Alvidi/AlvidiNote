#!/bin/bash
# Mide durante 25 segundos en qué se le va el tiempo a AlvidiNote (la tuya, no la copia de pruebas).
# Úsala mientras haces en la app lo que notas lento. Deja el resultado en engine/build/muestra.txt.
# No lee tus datos: solo apunta nombres de funciones del programa.
cd "$(dirname "$0")/.."
mkdir -p build
PID=$(pgrep -f "alviNote/AlvidiNote.app/Contents/MacOS/AlvidiNote" | head -1)
if [ -z "$PID" ]; then echo "AlvidiNote no está abierta" > build/medir.txt; exit 1; fi
echo "Midiendo" > build/medir.txt
sample "$PID" 25 1 -file build/muestra.txt >/dev/null 2>&1
echo "Hecho: $(date '+%H:%M:%S')" > build/medir.txt
nohup sh -c 'sleep 1; osascript -e "tell application \"Terminal\" to close (every window whose name contains \"Medir AlvidiNote\")"' >/dev/null 2>&1 &
exit 0
