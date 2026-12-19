# net-conf-sync

Tools for keeping network device configuration in git as plain text.

## swm-uci: Teltonika TSWOS switches (SWM282 & co.)

Syncs a switch's configuration with a config repo over SSH.
It tracks all of UCI (every package from `uci -N export`, except ignored ones, see below) and `/etc/dropbear/authorized_keys`, nothing else.

The config repo must be a git repo with one top-level directory per switch, named like the switch:

- `SWITCH/<package>.uci` holds `uci -N export <package>`,
- `SWITCH/authorized_keys` holds `/etc/dropbear/authorized_keys`,
- `SWITCH/version` holds `/etc/version`, the firmware version; it is never written to the switch.

Before running against a switch for the first time, create its directory with `mkdir`.
Switch names may contain letters, digits, `.`, `_` and `-`, and must start with a letter or digit.

```
swm-uci snapshot SWITCH...            # switch -> commit on refs/swm/live/SWITCH
swm-uci pull     SWITCH... [--force]  # snapshot, then git restore --source=swm/live/SWITCH -- SWITCH/
swm-uci diff     SWITCH...            # git diff from the live switch to the working tree
swm-uci fmt      SWITCH...            # rewrite SWITCH/*.uci the way `uci -N export` prints them
swm-uci apply    SWITCH...            # uci import changed packages, reload_config
```

Run it anywhere inside the config repo, or point at it with `-C DIR`.

### Diffs

This tool relies on git for all diffing.
`snapshot` builds a tree holding only `SWITCH/` with the switch's live files and commits it to `refs/swm/live/SWITCH`, on top of the previous snapshot.
It makes a new commit only when the live config changed, so `git log swm/live/SWITCH` is the history of what the switch actually ran.
The working tree, the index, `HEAD` and branches stay untouched.

`swm-uci diff SW1 SW2` fetches the live config and runs one `git diff --exit-code` from all of them to the working tree, limited to their directories.
That is what `apply` would change, except for packages that exist only on the switch (see below); the exit status is 1 if anything differs.
Untracked files in the switch directories show up as new files, because `apply` pushes them too.
It creates no snapshot and leaves the repo (objects, index) as it was.
For anything else, use the refs directly:

```
git diff swm/live/SW -- SW/                     # last snapshot -> working tree
git diff --exit-code swm/live/SW HEAD -- SW/    # last snapshot -> last commit
git log -p swm/live/SW                          # changes seen on the switch over time
```

The snapshot tree holds only `SW/`, so always limit the diff with `-- SW/`; otherwise every other file shows up as added.

### Pull and apply

`pull` copies the snapshot into the working tree like `git restore` does, and deletes tracked files of packages that are gone from the switch.
`pull`, `diff` and `apply` only deal with `SW/*.uci`, `SW/authorized_keys` and `SW/version`; other files in `SW/`, such as notes, are left alone.
It refuses to run when `SW/` has uncommitted or untracked changes; `pull --force` overwrites them.

`apply` replaces each changed package as a whole, so applying twice changes nothing.
It checks that each `SW/<package>.uci` starts with `package <package>`.
Packages that exist only on the switch are reported but never deleted; `diff` shows them as deleted.
`apply` skips the web UI's validation, so test changes on one switch first.
A change to the management VLAN, IP or SSH settings, or to `authorized_keys`, can cut off your access to the switch, and `ControlPersist` may hide that until the next fresh login.
This could be mitigated by scheduling a restore on the switch before applying and cancelling it once a new login succeeds, but that is out of scope here.

Before it touches the switch, `apply` refuses to push files that git ignores, and `.uci` files that are not valid UCI or not formatted the way `uci -N export` prints them (see Formatting).
`apply` imports the packages first and writes `authorized_keys` last.
Each switch has its own files with per-unit values; do not share them between switches.

### Formatting

`uci import` accepts more than `uci export` prints: other quoting, spaces instead of tabs, comments, `;` between commands.
A hand-edited file in such a form would change the switch, yet still differ from it afterwards, so `apply` refuses it.
`swm-uci fmt SWITCH` rewrites `SWITCH/*.uci` into exactly what `uci import` followed by `uci -N export` would print, and fails on files `uci` would reject.
Review its changes: `uci`'s parser has surprises, and `fmt` shows what would really be stored.
For example, a `;` right after an unquoted value drops the rest of the line, and a section type containing `#` is cut off there.
`tests/test_format.py` lists these cases.

The formatter is a Python port of the parser and printer in libuci (`file.c`, `list.c`), so no local `uci` is needed.

### Firmware upgrades

A firmware upgrade migrates the UCI config, so files pulled from older firmware must not be applied over it.
`apply` refuses to run when the switch's `/etc/version` differs from `SW/version`.
After an upgrade, `pull`, review the changes and commit them, then re-apply your own edits.

### Ignored packages

Some packages are rewritten by the switch at runtime, and they would show up as changed all the time.
List them in `.swm-uci-ignore` at the top level of the config repo, one per line, `#` starts a comment:

```
rms_connect_timer
profiles
```

Ignored packages are skipped by every command.
`pull` deletes tracked files of packages that became ignored.

### SSH

`swm-uci` runs plain `ssh SWITCH`, so the user (root) and other connection options go into `~/.ssh/config`.
The `SWITCH` argument is both the SSH host name and the directory name in the config repo.
`swm-uci` opens several connections per switch, so sharing one connection saves logins:

```
Host sw-*.example.org
    User root
    ControlMaster auto
    ControlPath ~/.ssh/cm-%C
    ControlPersist 60
```

With this, `swm-uci pull sw-123.example.org` keeps one connection open for 60 s and reuses it, and the files land in `sw-123.example.org/`.

## Tests

```
python3 -m unittest discover -s tests                   # formatter cases, plain Python
nix shell nixpkgs#uci -c tests/fuzz_uci.py              # formatter vs. a real uci binary
nix shell nixpkgs#uci nixpkgs#busybox -c tests/e2e.sh   # swm-uci end to end, without a switch
```

`tests/fuzz_uci.py` runs the cases from `test_format.py` and random inputs through both the formatter and `uci import` + `uci -N export`, and compares the results.
Give it config files as arguments to check those too, e.g. `/etc/config/*` from a firmware image.

`tests/e2e.sh` runs `swm-uci` against directories that stand in for switches.
It puts a stub `ssh` first in `PATH`, which runs the requested command locally, with `/etc/` mapped to such a directory and a real `uci` binary working on its `etc/config`.
Commands run under BusyBox `sh` when `busybox` is in `PATH`, as on the switch.
`reload_config` is only logged there.
This covers everything `swm-uci` does with git and with the files, but not how a real switch reacts to `uci import` and `reload_config`.
