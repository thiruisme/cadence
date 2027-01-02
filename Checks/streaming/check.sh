#!/bin/zsh
# check.sh up | down | build | <part> … : see README.md. One part after the other and at low priority, so that the Mac stays cool.
here="${0:A:h}"; work="${CADENCE_CHECKS:-$HOME/Library/Caches/cadence-checks}"; mkdir -p "$work"; core="$here/../../Cadence/Streaming"
up() {
    docker start cadence-jellyfin cadence-navidrome > /dev/null || return 1
    for p in "28097 18096" "24534 14533"; do set -- ${=p}; [ -f "$work/line-$1" ] && kill -0 "$(<"$work/line-$1")" 2>/dev/null || { nohup python3 "$here/rough.py" $1 $2 > /dev/null 2>&1 & echo $! > "$work/line-$1"; }; done
    for i in {1..60}; do [ "$(curl -sf http://127.0.0.1:18096/health)" = Healthy ] && curl -sf http://127.0.0.1:18096/System/Info/Public | grep -q Jellyfin && curl -sf http://127.0.0.1:14533/ping > /dev/null && curl -sf http://127.0.0.1:28097/_ctl > /dev/null && curl -sf http://127.0.0.1:24534/_ctl > /dev/null && return 0; sleep 0.5; done; echo "the servers do not answer"; return 1
}
down() { for p in 28097 24534; do f="$work/line-$p"; [ -f "$f" ] && { pid="$(<"$f")"; ps -p $pid -o command= | grep -q rough.py && kill $pid; : > "$f"; }; done; docker stop cadence-jellyfin cadence-navidrome > /dev/null; }
build() { nice -n 15 swiftc -O -wmo -D CHECKS -num-threads 4 -swift-version 6 -target arm64-apple-macos26.0 "$core"/*.swift "$here"/{host,listeners,ahead,main}.swift -o "$work/check.new" 2>&1 | grep -E "^/.*(error|warning)|^[A-Z].*(error|warning)" | sort -u | head -30; [ -f "$work/check.new" ] && mv "$work/check.new" "$work/check"; }
export LOGIN="${LOGIN:-$work/test.json}" MUSIC="${MUSIC:-$work/music}"
for part in "$@"; do case $part in
    up) up || exit 1;; down) down;; build) build || exit 1;;
    *) echo "== $part"; ROOT="$work/root-$part$ONLY" perl -e 'alarm shift; exec @ARGV' ${T:-90} nice -n 10 "$work/check" $part -streamDevice check$part$ONLY 2>&1; [ $? = 142 ] && echo "TOO SLOW";;
esac; done
