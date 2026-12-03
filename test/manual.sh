# Helpers for poking at ccmux by hand inside the test container:
#   docker build -t ccmux-test test && docker run --rm -it -v "$PWD":/src ccmux-test
#   source /src/test/manual.sh
export PATH=/src/bin:$PATH CCMUX_CLAUDE_CMD=/src/test/fake-claude
mkdir -p /root/proj1 /root/proj2
[ -d /root/proj1/.git ] || { cd /root/proj1 && git init -q && echo hello > a.txt && git add . && git -c user.email=a@b -c user.name=a commit -qm init && echo changed >> a.txt; }
cd /root/proj2 && echo x > b.txt
OT="tmux -L outer"
cap() { sleep "${1:-1}"; $OT capture-pane -p -t outer; }
key() { tmux -L ccmux send-keys -t "$1" "${@:2}"; }
