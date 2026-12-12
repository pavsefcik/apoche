#!/usr/bin/env bash
# Copies Alt Right's data into Apoché's support folder on first launch.
# Never moves, never overwrites: safe to run on every launch / by hand.
set -euo pipefail

SOURCE="$HOME/Library/Application Support/Alt Right"
TARGET="$HOME/Library/Application Support/Apoché"

mkdir -p "$TARGET"

for name in bookmarks.json history.json copy-history.json; do
  from="$SOURCE/$name"
  to="$TARGET/$name"
  if [ ! -f "$from" ]; then
    echo "skip  $name (no source)"
  elif [ -e "$to" ]; then
    echo "skip  $name (target exists)"
  else
    cp -p "$from" "$to"
    echo "copy  $name"
  fi
done

echo "Data directory: $TARGET"
