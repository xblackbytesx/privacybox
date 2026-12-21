#!/usr/bin/env bash
#
# Unpack single-game archives in place and delete each archive afterwards.
#
# Made for RomM's Convert library task, which in 5.5.2 skips archives: a 3DS
# folder of .7z files becomes a folder of .cia files it can convert. Every
# .7z/.zip directly in <dir> (not in sub-folders) must hold exactly one file
# with the wanted extension. That file is extracted next to the archive, and
# the archive is removed only after 7-Zip reported success and the size
# matches. Anything else in the archive (.nfo, .txt) is listed and dropped.
#
# DESTRUCTIVE: archives are deleted. Back up first and run with -n.
#
# Usage: ./unpack-archives.sh <dir> [--ext cia] [-n]
#   --ext   extension of the game file inside, default cia
#   -n      dry run, list what would happen and exit
#
# The romm-app container has 7zz and sees the library at /romm/library:
#   docker exec -it romm-app bash /romm/library/unpack-archives.sh \
#     /romm/library/roms/3ds -n

set -uo pipefail

usage() {
  grep '^# ' "$0" | cut -c3-
  exit 1
}

DRY_RUN=0
EXT="cia"
ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    -n | --dry-run) DRY_RUN=1 ;;
    --ext) EXT="${2:-}"; shift ;;
    -h | --help) usage ;;
    *) ARGS+=("$1") ;;
  esac
  shift
done

[[ ${#ARGS[@]} -eq 1 && -n "$EXT" ]] || usage
DIR="${ARGS[0]%/}"
EXT="${EXT#.}"
[[ -d "$DIR" ]] || { echo "No such directory: $DIR" >&2; exit 1; }

SEVEN_ZIP=""
for candidate in 7zz 7z 7za; do
  if command -v "$candidate" >/dev/null 2>&1; then
    SEVEN_ZIP="$candidate"
    break
  fi
done
[[ -n "$SEVEN_ZIP" ]] || { echo "No 7-Zip binary found (7zz, 7z, 7za)." >&2; exit 1; }

# Staged on the same filesystem so the final step is a rename, not a copy, and a
# half-written file never appears under its real name for the scanner to see.
STAGE="$DIR/.unpack-staging"
if [[ $DRY_RUN -eq 0 ]]; then
  mkdir -p "$STAGE" || exit 1
  trap 'rm -rf "$STAGE"' EXIT
fi

unpacked=0
skipped=0
failed=0

shopt -s nullglob nocaseglob
archives=("$DIR"/*.7z "$DIR"/*.zip)
shopt -u nocaseglob

[[ ${#archives[@]} -gt 0 ]] || { echo "No archives found in $DIR"; exit 0; }

for archive in "${archives[@]}"; do
  name="$(basename "$archive")"

  # "Path|Size" per file entry; folders have no Size line in -slt output.
  listing="$("$SEVEN_ZIP" l -ba -slt "$archive" 2>/dev/null)" || {
    echo "FAILED  unreadable: $name" >&2
    ((failed++))
    continue
  }
  mapfile -t entries < <(printf '%s\n' "$listing" | awk -F' = ' '
    /^Path = / { path = substr($0, 8) }
    /^Folder = \+/ { path = "" }
    /^Size = / { if (path != "") print path "|" $2; path = "" }')

  games=()
  extras=()
  for entry in "${entries[@]}"; do
    path="${entry%|*}"
    if [[ "${path,,}" == *".${EXT,,}" ]]; then
      games+=("$entry")
    else
      extras+=("${entry%|*}")
    fi
  done

  if [[ ${#games[@]} -ne 1 ]]; then
    echo "SKIP    ${#games[@]} .$EXT files inside: $name"
    ((skipped++))
    continue
  fi

  member="${games[0]%|*}"
  size="${games[0]##*|}"
  target="$DIR/$(basename "$member")"

  if [[ -e "$target" ]]; then
    echo "SKIP    already exists: $(basename "$target")   (from $name)"
    ((skipped++))
    continue
  fi

  if [[ $DRY_RUN -eq 1 ]]; then
    echo "UNPACK  $name -> $(basename "$target")"
    [[ ${#extras[@]} -eq 0 ]] || printf '        drops: %s\n' "${extras[@]}"
    continue
  fi

  rm -rf "${STAGE:?}"/*
  # e = no paths, so a member stored in a sub-folder still lands flat. 7-Zip
  # checks each member's CRC while extracting and exits non-zero on a mismatch.
  if ! "$SEVEN_ZIP" e -y -o"$STAGE" "$archive" "$member" >/dev/null 2>&1; then
    echo "FAILED  extract error, archive kept: $name" >&2
    ((failed++))
    continue
  fi

  staged="$STAGE/$(basename "$member")"
  actual="$(stat -c %s "$staged" 2>/dev/null || echo -1)"
  if [[ "$actual" != "$size" ]]; then
    echo "FAILED  size $actual, expected $size, archive kept: $name" >&2
    ((failed++))
    continue
  fi

  if ! mv -n "$staged" "$target" || [[ -e "$staged" ]]; then
    echo "FAILED  could not move into place, archive kept: $name" >&2
    ((failed++))
    continue
  fi

  rm -f "$archive" && echo "OK      $name -> $(basename "$target")"
  [[ ${#extras[@]} -eq 0 ]] || printf '        dropped: %s\n' "${extras[@]}"
  ((unpacked++))
done

[[ $DRY_RUN -eq 1 ]] && exit 0
echo
echo "Unpacked $unpacked, skipped $skipped, failed $failed."
[[ $failed -eq 0 ]]
