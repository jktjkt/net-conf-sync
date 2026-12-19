#!/usr/bin/env bash
# End-to-end test of swm-uci against fake switches.
#
# `ssh HOST CMD` is replaced by a script that runs CMD locally against $W/switches/HOST/etc/...,
# using a real `uci` binary. Like real ssh, it reads (and discards) its stdin for commands that take no input.
# Needs uci, git and python3 in PATH; commands run under busybox sh if busybox is there, like on the switch.
# Run: nix shell nixpkgs#uci nixpkgs#busybox -c tests/e2e.sh
set -u
SWM=$(cd "$(dirname "$0")/.." && pwd)/swm-uci
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
command -v uci >/dev/null || { echo "e2e: needs uci in PATH" >&2; exit 2; }
UCI=$(command -v uci)
SH=sh
command -v busybox >/dev/null && SH="$(command -v busybox) sh"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

fails=0
ok() { echo "ok   $*"; }
fail() { echo "FAIL $*"; fails=$((fails + 1)); }
check() { local desc=$1; shift; if "$@"; then ok "$desc"; else fail "$desc"; fi; }
# expect_rc DESC RC CMD...: run CMD (output to $W/out), check its exit status
expect_rc() { local desc=$1 rc=$2; shift 2; "$@" >"$W/out" 2>&1; local got=$?
    if [ "$got" = "$rc" ]; then ok "$desc"; else fail "$desc (exit $got, want $rc)"; sed 's/^/     /' "$W/out"; fi; }
has() { grep -q -- "$1" "$W/out"; }

mkdir -p "$W/bin"
cat >"$W/bin/ssh" <<EOF
#!/bin/sh
h=\$1; shift
r=$W/switches/\$h
[ -d "\$r" ] || { echo "ssh: no such host \$h" >&2; exit 255; }
cmd=\$(printf '%s' "\$*" | sed -E -e "s#/etc/#\$r/etc/#g" -e "s#(^|[;&| ])uci #\\1$UCI -c \$r/etc/config #g")
case "\$cmd" in
  reload_config) echo reload >>"\$r/reload.log"; exit 0;;
  *import*|*"cat >"*) exec $SH -c "\$cmd";;
  *) cat >/dev/null; exec $SH -c "\$cmd" </dev/null;;
esac
EOF
chmod +x "$W/bin/ssh"
export PATH="$W/bin:$PATH"

mkswitch() {
    local r=$W/switches/$1
    mkdir -p "$r/etc/config" "$r/etc/dropbear"
    printf "config bridge-vlan\n\toption vlan '202'\n\tlist ports 'port1:t'\n" >"$r/etc/config/network"
    printf "config port\n\toption name 'port1'\n" >"$r/etc/config/poe"
    printf "config timer\n\toption t '1'\n" >"$r/etc/config/rms_connect_timer"
    echo "ssh-ed25519 AAAA k" >"$r/etc/dropbear/authorized_keys"
    echo "SWM2_R_00.01.11.1" >"$r/etc/version"
}
mkswitch sw1.x
mkswitch sw2.x
S1=$W/switches/sw1.x

R=$W/repo
mkdir -p "$W/norepo" "$R"
expect_rc 'dies outside a git repo' 1 "$SWM" -C "$W/norepo" diff sw1.x
has 'not inside a git work tree' || fail 'message: not inside a git work tree'
git -C "$R" init -q
cd "$R" || exit 2
expect_rc 'dies without the switch directory' 1 "$SWM" pull sw1.x
for n in .hidden a..b x.lock 'a b' -oProxyCommand=x; do
    expect_rc "rejects switch name $n" 1 "$SWM" diff -- "$n"
done
mkdir sw1.x sw2.x
printf "# rewritten by the switch\nrms_connect_timer\n" >.swm-uci-ignore

# pull, snapshot
expect_rc 'pull' 0 "$SWM" pull sw1.x sw2.x
check 'pull writes packages, authorized_keys and version' \
    test -f sw1.x/network.uci -a -f sw1.x/poe.uci -a -f sw1.x/authorized_keys -a -f sw1.x/version
check 'pull skips ignored packages' test ! -e sw1.x/rms_connect_timer.uci
check 'pulled files are already formatted' "$SWM" fmt sw1.x
git add -A && git commit -qm init
expect_rc 'snapshot of an unchanged switch' 0 "$SWM" snapshot sw1.x
has unchanged || fail 'snapshot reports unchanged'
check 'snapshot tree holds only the switch directory' \
    test "$(git ls-tree --name-only swm/live/sw1.x)" = sw1.x

# diff
refs() { git for-each-ref refs/swm --format='%(refname) %(objectname)'; }
objs() { git count-objects | cut -d' ' -f1; }
expect_rc 'diff of a switch in sync' 0 "$SWM" diff sw1.x sw2.x
printf "config timer\n\toption t '2'\n" >"$S1/etc/config/rms_connect_timer"
expect_rc 'ignored package changing on the switch is not a difference' 0 "$SWM" diff sw1.x
sed -i "s/'202'/'645'/" "$S1/etc/config/network"
before_refs=$(refs) before_objs=$(objs)
expect_rc 'diff shows drift on the switch' 1 "$SWM" diff sw1.x sw2.x
has "-	option vlan '645'" || fail 'diff content: switch side'
has "+	option vlan '202'" || fail 'diff content: repo side'
check 'diff moves no refs' test "$(refs)" = "$before_refs"
check 'diff leaves no objects in the repo' test "$(objs)" = "$before_objs"
printf "package lldp\n\nconfig x\n" >sw2.x/lldp.uci
expect_rc 'diff shows untracked files' 1 "$SWM" diff sw2.x
has 'new file' || fail 'diff content: untracked file as new file'
check 'diff leaves the index alone' test "$(git status --porcelain sw2.x)" = '?? sw2.x/lldp.uci'

# pull refuses a dirty directory
expect_rc 'pull refuses untracked files' 1 "$SWM" pull sw2.x
mv sw2.x/lldp.uci "$W/lldp.uci"
echo '# edit' >>sw1.x/poe.uci
expect_rc 'pull refuses uncommitted edits' 1 "$SWM" pull sw1.x
expect_rc 'pull --force' 0 "$SWM" pull --force sw1.x
check 'pull --force takes the switch state' grep -q "'645'" sw1.x/network.uci
check 'snapshot history grows on change' test "$(git rev-list --count swm/live/sw1.x)" = 2
git checkout -q -- sw1.x

# apply: checks before touching the switch
writes() { cat "$S1/reload.log" 2>/dev/null | wc -l; }
printf "package network\nconfig bridge-vlan\n    option vlan \"300\"\n    list ports port1:t\n" >sw1.x/network.uci
expect_rc 'apply refuses unformatted files' 1 "$SWM" apply sw1.x
check 'nothing was written' test "$(writes)" = 0
expect_rc 'fmt' 0 "$SWM" fmt sw1.x
has reformatted || fail 'fmt reports the reformatted file'
check 'fmt output' grep -q "^	option vlan '300'$" sw1.x/network.uci
printf "package poe\n" >sw1.x/wrong.uci
expect_rc 'apply refuses a package line not matching the file name' 1 "$SWM" apply sw1.x
mv sw1.x/wrong.uci "$W/wrong.uci"
printf "package bad\nconfig x\n\toption a '1\n" >sw1.x/bad.uci
expect_rc 'fmt refuses invalid UCI' 1 "$SWM" fmt sw1.x
mv sw1.x/bad.uci "$W/bad.uci"
echo '*.local.uci' >.gitignore
printf "package x\n" >sw1.x/x.local.uci
expect_rc 'apply refuses gitignored files' 1 "$SWM" apply sw1.x
mv sw1.x/x.local.uci "$W/x.local.uci"
echo 'SWM2_R_00.01.11.2' >"$S1/etc/version"
expect_rc 'apply refuses a firmware mismatch' 1 "$SWM" apply sw1.x
echo 'SWM2_R_00.01.11.1' >"$S1/etc/version"
check 'still nothing was written' test "$(writes)" = 0

# apply
echo "ssh-ed25519 BBBB k2" >>sw1.x/authorized_keys
expect_rc 'apply' 0 "$SWM" apply sw1.x
has 'updated network authorized_keys' || fail 'apply reports what it updated'
check 'switch has the new VLAN' grep -q "'300'" "$S1/etc/config/network"
check 'reload_config ran once' test "$(writes)" = 1
check 'authorized_keys has mode 600' test "$(stat -c %a "$S1/etc/dropbear/authorized_keys")" = 600
check 'authorized_keys content' grep -q BBBB "$S1/etc/dropbear/authorized_keys"
expect_rc 'apply again is a no-op' 0 "$SWM" apply sw1.x
has 'in sync' || fail 'second apply reports in sync'
check 'no second reload_config' test "$(writes)" = 1
expect_rc 'diff after apply' 0 "$SWM" diff sw1.x

# ssh must not eat stdin: a while-read loop reaches every switch
printf "sw1.x\nsw2.x\n" >"$W/list"
: >"$W/loop"
while read -r sw; do "$SWM" snapshot "$sw" >>"$W/loop"; done <"$W/list"
check 'while-read loop reaches every switch' test "$(wc -l <"$W/loop")" = 2

# values with line breaks and \r, and files swm-uci does not manage
printf "config port 'p'\n\toption descr 'line one\npackage evil\nline three'\n\toption cr 'a\rb'\n" >"$S1/etc/config/poe"
echo 'rack 2, port 14' >sw1.x/NOTES
git add -A && git commit -qm 'notes'
expect_rc 'pull of a value containing a line "package evil" and a \r' 0 "$SWM" pull sw1.x
check 'no bogus package from a line inside a value' test ! -e sw1.x/evil.uci
check 'the value spanning lines is complete' grep -q "^line three'$" sw1.x/poe.uci
check 'the \r is kept' grep -q "$(printf "'a\rb'")" sw1.x/poe.uci
git add -A && git commit -qm 'pulled'
check 'fmt keeps such values' "$SWM" fmt sw1.x
expect_rc 'diff is clean after pulling them' 0 "$SWM" diff sw1.x
sed -i "s/$(printf '\r')/X/" sw1.x/poe.uci
expect_rc 'diff sees a changed \r' 1 "$SWM" diff sw1.x
git checkout -q -- sw1.x/poe.uci
expect_rc 'apply of such values is a no-op' 0 "$SWM" apply sw1.x
has 'in sync' || fail 'apply reports in sync'
echo 'more notes' >>sw1.x/NOTES
expect_rc 'pull ignores unmanaged files, even modified ones' 0 "$SWM" pull sw1.x
check 'pull keeps unmanaged files' grep -q 'more notes' sw1.x/NOTES
expect_rc 'diff ignores unmanaged files' 0 "$SWM" diff sw1.x
git checkout -q -- sw1.x/NOTES

# packages only on the switch are reported once
printf "config x\n" >"$S1/etc/config/lldp"
sed -i "s/'300'/'301'/" sw1.x/network.uci
expect_rc 'apply with a package only on the switch' 0 "$SWM" apply sw1.x
check 'it is reported once' test "$(grep -c 'lldp exists only on the switch' "$W/out")" = 1

echo
if [ "$fails" = 0 ]; then echo "e2e: all passed"; else echo "e2e: $fails failed"; exit 1; fi
