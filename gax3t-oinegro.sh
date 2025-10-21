#!/usr/bin/env bash
# finditem.sh - Flexible search tool for filenames, file contents, archives and packages
# Usage examples:
#   ./finditem.sh letmein                 # filename search in current dir (case-insensitive)
#   ./finditem.sh -r letmein              # search from / (may be slow)
#   ./finditem.sh -c letmein              # search contents (text files)
#   ./finditem.sh -a letmein              # search inside archives (zip/tar/7z)
#   ./finditem.sh -p letmein              # search package repos & installed pkgs
#   ./finditem.sh -f -c -a -p -r letmein  # combine modes, search from /

set -euo pipefail

QUERY=""
ROOT="."             # default scope
MODE_FIND=1          # default: filename search
MODE_CONTENT=0
MODE_ARCHIVE=0
MODE_PACKAGE=0
VERBOSE=0

usage() {
  cat <<EOF
Usage: $0 [options] <query>
Options:
  -r        search from filesystem root (/) instead of current dir (slow)
  -c        search file contents (text) recursively
  -a        search inside archives (zip/tar/7z)
  -p        search package names & installed packages (apt/dpkg/pacman/rpm)
  -f        only filename search (default if no -c/-a/-p specified)
  -v        verbose
  -h        show this help
Example:
  $0 -a -c letmein
EOF
  exit 1
}

# parse args
while getopts ":rcapfvh" opt; do
  case "$opt" in
    r) ROOT="/" ;;
    c) MODE_CONTENT=1; MODE_FIND=0 ;;
    a) MODE_ARCHIVE=1; MODE_FIND=0 ;;
    p) MODE_PACKAGE=1; MODE_FIND=0 ;;
    f) MODE_FIND=1; MODE_CONTENT=0; MODE_ARCHIVE=0; MODE_PACKAGE=0 ;;
    v) VERBOSE=1 ;;
    h|*) usage ;;
  esac
done
shift $((OPTIND-1))

if [ $# -lt 1 ]; then usage; fi
QUERY="$1"

# helpers
echoinfo() { printf "\e[1;34m[+]\e[0m %s\n" "$*"; }
echowarn() { printf "\e[1;33m[!]\e[0m %s\n" "$*"; }
echook() { printf "\e[1;32m[OK]\e[0m %s\n" "$*"; }

# detect available tools
command_exists() { command -v "$1" >/dev/null 2>&1; }

RG=""
if command_exists rg; then RG="rg"; fi

LOCATE=""
if command_exists locate && command_exists updatedb; then LOCATE="locate"; fi

SEVENZ=""
if command_exists 7z; then SEVENZ="7z"; fi

ZIP=""
if command_exists unzip; then ZIP="unzip"; fi

TAR=""
if command_exists tar; then TAR="tar"; fi

APT=""
if command_exists apt-cache || command_exists apt; then APT="apt"; fi

PACMAN=""
if command_exists pacman; then PACMAN="pacman"; fi

RPM=""
if command_exists rpm; then RPM="rpm"; fi

DPKG=""
if command_exists dpkg; then DPKG="dpkg"; fi

# --- Filename search ---
do_find() {
  echoinfo "Filename search for '$QUERY' under '$ROOT'..."
  # Prefer locate for speed if root search and locate available
  if [ "$ROOT" = "/" ] && [ -n "$LOCATE" ]; then
    if [ "$VERBOSE" -eq 1 ]; then echoinfo "Using locate (fast)"; fi
    # ensure locate DB updated? don't run updatedb by default (requires sudo)
    LOCATE_CMD="$LOCATE -i --regex '.*${QUERY}.*'"
    eval "$LOCATE_CMD" 2>/dev/null | sed -n '1,200p' || true
  else
    # use find (case-insensitive name match)
    find "$ROOT" -type f -iname "*${QUERY}*" -print 2>/dev/null | sed -n '1,500p' || true
  fi
}

# --- Content search ---
do_content() {
  echoinfo "Content search for '$QUERY' under '$ROOT' (text files)..."
  if [ -n "$RG" ]; then
    # ripgrep: binary files ignored by default
    if [ "$ROOT" = "/" ]; then
      $RG -S --hidden -n --no-ignore-vcs "$QUERY" "$ROOT" 2>/dev/null | sed -n '1,500p' || true
    else
      $RG -S --hidden -n --no-ignore-vcs "$QUERY" "$ROOT" 2>/dev/null | sed -n '1,500p' || true
    fi
  else
    # fallback to grep
    if [ "$ROOT" = "/" ]; then
      grep -RIn --exclude-dir={proc,sys,dev,tmp} --binary-files=without-match "$QUERY" "$ROOT" 2>/dev/null | sed -n '1,500p' || true
    else
      grep -RIn --binary-files=without-match "$QUERY" "$ROOT" 2>/dev/null | sed -n '1,500p' || true
    fi
  fi
}

# --- Archive search ---
# We will find typical archives and list their contents to see if any entry matches QUERY
do_archive() {
  echoinfo "Archive search for '$QUERY' under '$ROOT' (zip/tar/7z)..."
  # find candidate archives
  mapfile -t ARCHIVES < <(find "$ROOT" -type f \( -iname "*.zip" -o -iname "*.tar" -o -iname "*.tar.gz" -o -iname "*.tgz" -o -iname "*.tar.bz2" -o -iname "*.tbz2" -o -iname "*.7z" \) 2>/dev/null || true)
  [ "${#ARCHIVES[@]}" -eq 0 ] && echowarn "No archives found in scope." && return

  # iterate archives but be careful not to explode runtime; limit iterations if huge
  COUNT=0
  for a in "${ARCHIVES[@]}"; do
    COUNT=$((COUNT+1))
    # quick scan: check if archive filename already matches
    if echo "$a" | grep -qi "$QUERY"; then
      printf "%s\n" "$a"
      continue
    fi

    # list contents depending on type
    lc=$(echo "$a" | tr '[:upper:]' '[:lower:]')
    case "$lc" in
      *.zip)
        if [ -n "$ZIP" ]; then
          if $ZIP -l "$a" 2>/dev/null | awk '{print $4}' | grep -i "$QUERY" >/dev/null 2>&1; then
            echo "$a : contains -> $(unzip -l "$a" 2>/dev/null | awk '{print $4}' | grep -i "$QUERY" | head -n1)"
          fi
        fi
        ;;
      *.tar|*.tar.gz|*.tgz|*.tar.bz2|*.tbz2)
        if [ -n "$TAR" ]; then
          if $TAR -tf "$a" 2>/dev/null | grep -i "$QUERY" >/dev/null 2>&1; then
            echo "$a : contains -> $($TAR -tf "$a" 2>/dev/null | grep -i "$QUERY" | head -n1)"
          fi
        fi
        ;;
      *.7z)
        if [ -n "$SEVENZ" ]; then
          if $SEVENZ l "$a" 2>/dev/null | awk '{print $6,$7,$8,$9,$10}' | grep -i "$QUERY" >/dev/null 2>&1; then
            echo "$a : contains -> $($SEVENZ l "$a" 2>/dev/null | grep -i "$QUERY" | head -n1)"
          fi
        fi
        ;;
    esac

    # optional stop early to avoid long runs
    if [ $COUNT -ge 500 ]; then
      echowarn "Scanned 500 archives; stopping to avoid heavy I/O. Narrow scope or run again with a smaller path."
      break
    fi
  done
}

# --- Package search ---
do_package() {
  echoinfo "Searching package names & installed packages for '$QUERY'..."
  FOUND=0
  # apt / dpkg
  if [ -n "$APT" ] || [ -n "$DPKG" ]; then
    if command_exists apt-cache; then
      echoinfo "apt-cache search (repo) results:"
      apt-cache search --names-only "$QUERY" 2>/dev/null | sed -n '1,200p' || true
      FOUND=1
    fi
    if command_exists dpkg; then
      echoinfo "dpkg -l (installed) results:"
      dpkg -l 2>/dev/null | grep -i "$QUERY" || true
      FOUND=1
    fi
  fi

  # pacman
  if [ -n "$PACMAN" ]; then
    echoinfo "pacman -Ss (repo) / pacman -Qs (installed):"
    pacman -Ss "$QUERY" 2>/dev/null | sed -n '1,200p' || true
    pacman -Qs "$QUERY" 2>/dev/null | sed -n '1,200p' || true
    FOUND=1
  fi

  # rpm
  if [ -n "$RPM" ]; then
    echoinfo "rpm -qa (installed) results:"
    rpm -qa | grep -i "$QUERY" || true
    FOUND=1
  fi

  if [ "$FOUND" -eq 0 ]; then
    echowarn "No supported package manager detected on this system."
  fi
}

# Decide modes if none explicitly set: default to filename-only
if [ "$MODE_FIND" -eq 1 ] && [ "$MODE_CONTENT" -eq 0 ] && [ "$MODE_ARCHIVE" -eq 0 ] && [ "$MODE_PACKAGE" -eq 0 ]; then
  # keep MODE_FIND=1
  :
fi

# Run chosen modes
if [ "$MODE_FIND" -eq 1 ]; then
  do_find
fi

if [ "$MODE_CONTENT" -eq 1 ]; then
  do_content
fi

if [ "$MODE_ARCHIVE" -eq 1 ]; then
  do_archive
fi

if [ "$MODE_PACKAGE" -eq 1 ]; then
  do_package
fi

# If user provided multiple modes, run them all (above).
# Final note
echook "Search finished."
