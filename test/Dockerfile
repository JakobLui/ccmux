FROM bash:3.2
RUN apk add --no-cache tmux git less ranger delta lazygit jq ncurses procps coreutils >/dev/null || apk add --no-cache tmux git less ranger delta jq ncurses procps
ENV LANG=C.UTF-8 TERM=xterm-256color HOME=/root
WORKDIR /root
