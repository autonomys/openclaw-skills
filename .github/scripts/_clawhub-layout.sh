#!/usr/bin/env bash
# Shared by the CI scripts in this directory. Source this file; do not run it.

# Mirror what `clawhub publish` uploads and `clawhub install` writes: files that
# are not git-ignored, minus .clawhubignore patterns and dotfiles, flattened into
# the destination with no executable bits.
# Usage: lay_out_like_clawhub <skill source dir> <destination dir>
lay_out_like_clawhub() {
  local src="$1"
  local dest="$2"
  local dropped file

  dropped="$(mktemp)"
  if [[ -f "$src/.clawhubignore" ]]; then
    git -C "$src" ls-files --cached --others --ignored --exclude-from="$src/.clawhubignore" >"$dropped"
  fi

  mkdir -p "$dest"
  git -C "$src" ls-files --cached --others --exclude-standard | while IFS= read -r file; do
    case "/$file" in */.*) continue ;; esac
    if grep -qxF "$file" "$dropped"; then continue; fi
    mkdir -p "$dest/$(dirname "$file")"
    cp "$src/$file" "$dest/$file"
    chmod 644 "$dest/$file"
  done
  rm -f "$dropped"
}
