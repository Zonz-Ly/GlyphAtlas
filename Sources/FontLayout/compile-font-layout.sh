#!/bin/bash
set -euo pipefail
CORE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$CORE/../.." && pwd)"
ARCH="$1"
OUT="$2"
mkdir -p "$OUT"
COMPILER="$(command -v clang++)"
SDK="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
FLAGS=(-std=c++17 -Wall -Wextra -mmacosx-version-min=12.0 -arch "$ARCH" -I "$ROOT/Sources" -I "$CORE")
FLAGS+=(-isysroot "$SDK" -O2 -flto -ffunction-sections -fdata-sections -fvisibility=hidden -fvisibility-inlines-hidden)
SOURCES=("$CORE"/*.cpp "$CORE"/*.mm)
# LTO objects belong to a particular compiler and SDK, not just a flag list.
printf -v CONFIGURATION '%q ' "$COMPILER" "$("$COMPILER" --version)" \
  "$(xcrun --sdk "$SDK" --show-sdk-version)" "$(cksum < "$0")" "${FLAGS[@]}" "${SOURCES[@]}"
CONFIGURATION_FILE="$OUT/.compile-flags"
dependencies_current() {
  # A recipe is needed for make -q to report an outdated object. -q never
  # executes it; the actual compilation below remains the only build command.
  make -r -q -f "$1" -f - "$2" 2>/dev/null <<'MAKE'
%.o:
	@:
MAKE
}
REBUILD=false
if [[ ! -f "$CONFIGURATION_FILE" || "$(cat "$CONFIGURATION_FILE")" != "$CONFIGURATION" ]]; then
  REBUILD=true
  # Discard objects from removed or renamed translation units.
  rm -f "$OUT"/*.o "$OUT"/*.d "$CONFIGURATION_FILE"
fi
for SOURCE in "${SOURCES[@]}"; do
  OBJECT="$OUT/$(basename "${SOURCE%.*}").o"
  DEPENDENCIES="${OBJECT%.o}.d"
  # Clang records actual dependencies, including escaped paths. A missing
  # header makes make's dependency check fail and forces a fresh compilation.
  if [[ "$REBUILD" == false && -f "$OBJECT" && -f "$DEPENDENCIES" ]] &&
      dependencies_current "$DEPENDENCIES" "$OBJECT"; then continue; fi
  COMPILE_FLAGS=("${FLAGS[@]}")
  if [[ "$SOURCE" == *.mm ]]; then
    COMPILE_FLAGS+=(-fobjc-arc)
  fi
  "$COMPILER" "${COMPILE_FLAGS[@]}" -MMD -MF "$DEPENDENCIES" \
    -MQ "$OBJECT" -c "$SOURCE" -o "$OBJECT"
done
printf '%s' "$CONFIGURATION" > "$CONFIGURATION_FILE"
