#!/usr/bin/env bash
# Install ccmux.
#   ./install.sh                 install to ~/.local/bin + ~/.local/lib/ccmux (or under $PREFIX)
#   ./install.sh --deps          also install tmux/ranger/lazygit/delta via brew/apt/dnf/pacman
#   ./install.sh --uninstall     remove it
set -e

SRC_DIR=$(cd "$(dirname "$0")" && pwd)
BIN_DIR=${PREFIX:+$PREFIX/bin}
BIN_DIR=${BIN_DIR:-$HOME/.local/bin}
LIB_DIR=${BIN_DIR%/bin}/lib/ccmux   # bin/ccmux looks for ../lib/ccmux next to itself
CONF_DIR=${XDG_CONFIG_HOME:-$HOME/.config}/ccmux

say() { printf '\033[1;38;5;208m==>\033[0m %s\n' "$*"; }
has() { command -v "$1" >/dev/null 2>&1; }

install_deps() {
  if has brew; then
    say "brew install tmux ranger lazygit git-delta"
    brew install tmux ranger lazygit git-delta
  elif has apt-get; then
    say "apt-get install tmux ranger lazygit git-delta"
    sudo apt-get install -y tmux ranger lazygit git-delta ||
      sudo apt-get install -y tmux ranger git-delta ||
      sudo apt-get install -y tmux ranger
  elif has dnf; then
    sudo dnf install -y tmux ranger git-delta lazygit || sudo dnf install -y tmux ranger
  elif has pacman; then
    sudo pacman -S --needed tmux ranger lazygit git-delta
  else
    say "no supported package manager found; install tmux, ranger, lazygit and delta manually"
  fi
}

case ${1:-} in
  --uninstall)
    rm -f "$BIN_DIR/ccmux"
    for f in "$SRC_DIR"/lib/ccmux/*.sh; do rm -f "$LIB_DIR/${f##*/}"; done
    rmdir "$LIB_DIR" 2>/dev/null || true
    say "removed $BIN_DIR/ccmux and $LIB_DIR (config in $CONF_DIR left in place)"
    exit 0 ;;
  --deps) install_deps ;;
  "") ;;
  *) echo "usage: $0 [--deps|--uninstall]" >&2; exit 1 ;;
esac

mkdir -p "$BIN_DIR" "$LIB_DIR"
# lib first: a running ccmux calls the binary all the time (hooks, status line)
cp "$SRC_DIR"/lib/ccmux/*.sh "$LIB_DIR/"
cp "$SRC_DIR/bin/ccmux" "$BIN_DIR/ccmux.new"
chmod 755 "$BIN_DIR/ccmux.new"
mv -f "$BIN_DIR/ccmux.new" "$BIN_DIR/ccmux"
say "installed $BIN_DIR/ccmux (modules in $LIB_DIR)"
if "$BIN_DIR/ccmux" ls 2>/dev/null | grep -q '^[* ] [0-9]'; then
  say "ccmux is running: restart it (ccmux stop, then ccmux) to pick up the new version"
fi

mkdir -p "$CONF_DIR"
cp "$SRC_DIR/ccmux.conf.example" "$CONF_DIR/config.example"
[ -f "$CONF_DIR/config" ] || cp "$SRC_DIR/ccmux.conf.example" "$CONF_DIR/config"

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) say "add $BIN_DIR to your PATH, e.g.:"
     printf '     echo '\''export PATH="%s:$PATH"'\'' >> ~/.zshrc\n' "$BIN_DIR" ;;
esac

echo
"$BIN_DIR/ccmux" doctor || true
has tmux || { echo; say "tmux is required: run ./install.sh --deps (or brew install tmux)"; }
echo
say "run 'ccmux' in a project directory to start"
