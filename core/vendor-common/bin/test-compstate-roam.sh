#!/usr/bin/env bash
# test-compstate-roam.sh [<nowhere_roamd.sh>] [--mutate] -- an app's per-user component state roams (NWP-20261230-06).
#
# WHY THIS IS COMMITTED. Backlog §B, "The boot wake reaches no receiver of an app that enables its boot receivers at
# run time ...": a car-key app declares its boot receivers disabled and enables them while it runs. That enabled state
# is PackageManager's per-user state, every login mints a new user, and so after the Auto sweep reinstalls the app its
# BOOT_COMPLETED resolves to no receiver. roamd now records each third-party app's enabled and disabled components at
# every seal (compstate_seal_capture, into the sealed chooser file nowhere-compstate) and sets them back at the grant
# and at each RESTORE-ODDATA (compstate_apply), once per package per session, before the boot wake.
#
# test-a11y-roam.sh does not fit: it pins Secure-settings keys through a `settings` stub, not PackageManager state read
# from `dumpsys package packages` and written by `cmd package enable` / `cmd package disable`.
#
#   C1 capture after the grant's apply: user 11's enabled and disabled components of a /data/app package are recorded;
#      user 12's lines, a /system package's and a runtime-permission line are not; mode 600, no temp file left
#   C2 no .compapplied -> the record is untouched
#   C3 a failed dump, an empty dump, a dump with no `Package [` line and one with no `User 11:` line -> untouched
#   C4 a kept On-demand app not installed keeps its old lines, an unkept one loses them, an installed one not in
#      .compdone keeps its old lines, an installed one in .compdone takes its live (empty) state
#   C5 apply at the grant: the `cmd package` argv exactly as recorded, only for installed packages; .compdone and .compapplied;
#      an answer without `new state:` fails the call and writes no marker; one failing package does not stop another
#   C6 a pkg call applies that package only, takes no listing, and makes no call the second time this session
#   C7 no log line names a package or a class
#   C8 first record: no old record, an installed /data/app package not in .compdone -> its enabled receiver is `e`,
#      and the capture adds that package to .compdone
#   C9 repeated seals after a grant with no record: the second seal captures a later change; a carried app whose
#      apply has not run keeps its old lines over the same seals
#   C10 a live class line with a blank inside is dropped and counted malformed, never joined into a valid class
#   C11 nine components of one app (NWP-20270107-34): 2 to 8 calls start before the first one ends, the ninth is
#      waited for too, all nine count and the app is in .compdone
#   C12 nine components of two apps, one answer without `new state:` for the app that is not the last in the record:
#      8 set, 1 failed, that app alone stays out of .compdone, no .compapplied
#   H1-H6 the hooks in nowhere_roamd.sh: the out op, the grant, the odrestore arm, the `in` clears and the reap
#   H7 no bare `wait` in compstate_apply or compstate_wait: the odrestore arm's shell can hold other jobs
#
# The four functions (pkgname_ok, compstate_seal_capture, compstate_wait, compstate_apply) are extracted from nowhere_roamd.sh BY NAME,
# never copied, and /data/user is re-rooted into the temp root. dumpsys, pm and cmd are stub executables on PATH (the code
# calls them through `timeout`). Every case runs under every shell found (bash, sh, dash, mksh). The `dumpsys package
# packages` fixture follows AOSP Settings.dumpPackageLPr, as the roamd comment says; it is not a device capture.
#
#   bash test-compstate-roam.sh            # the cases
#   bash test-compstate-roam.sh --mutate   # ... plus mutants X1-X18 that must each CONVICT in the cases their label
#                                          # names, under every shell
set -uo pipefail

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SUT="$a" ;; esac; done
SUT="${SUT:-$(dirname "$0")/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }

SHELLS=""
for s in bash sh dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done
[ -n "$SHELLS" ] || { echo "no shell to run under" >&2; exit 2; }
echo "shells:$SHELLS"

TAB=$(printf '\t')

# The stub executables. dumpsys prints $FX/dump (none: an empty dump) and exits $DUMPRC. pm logs its argv to $PMLOG;
# `list packages` prints $FX/pkgs; an enable or disable is only logged and answered, so a return to `pm` shows in C5.
# cmd logs `cmd <argv>` to the same file; `package enable|disable` answers as the phone does, unless PMMODE=noword (exit
# 0, no `new state:`), the component is $NOWORD (the same, for one call) or its package is $PMFAIL. Like the phone it
# prints nothing and exits 1 when its descriptor 0, 1 or 2 is a regular file. The call for $HOLD ends, and logs `end`,
# when nine calls have started, or after 1 s; the call for $LATE answers after 0.3 s.
BIN="$W/bin"; mkdir -p "$BIN"
cat > "$BIN/dumpsys" <<'EOF'
#!/bin/sh
[ -f "$FX/dump" ] && cat "$FX/dump"
exit "${DUMPRC:-0}"
EOF
cat > "$BIN/pm" <<'EOF'
#!/bin/sh
echo "$*" >> "$PMLOG"
case "$1" in
  list) [ -f "$FX/pkgs" ] && sed 's/^/package:/' "$FX/pkgs"; exit 0 ;;
  enable|disable)
    echo "Component {$4} new state: ${1}d"; exit 0 ;;
esac
exit 0
EOF
cat > "$BIN/cmd" <<'EOF'
#!/bin/sh
echo "cmd $*" >> "$PMLOG"
for n in 0 1 2; do [ -f "/proc/$$/fd/$n" ] && exit 1; done
case "$1 $2" in "package enable"|"package disable") ;; *) exit 0 ;; esac
if [ "$5" = "${HOLD:-none}" ]; then
  i=0
  while [ "$i" -lt 20 ] && [ "$(grep -c '^cmd package ' "$PMLOG")" -lt 9 ]; do sleep 0.05; i=$((i+1)); done
  echo "end $5" >> "$PMLOG"
fi
[ "$5" = "${LATE:-none}" ] && sleep 0.3
case "$5" in "${PMFAIL:-none}"/*) echo "Error: no such component"; exit 1 ;; esac
if [ "${PMMODE:-ok}" = noword ] || [ "$5" = "${NOWORD:-none}" ]; then echo "Component {$5}"; exit 0; fi
echo "Component {$5} new state: ${2}d"
exit 0
EOF
chmod 755 "$BIN/dumpsys" "$BIN/pm" "$BIN/cmd"
[ -e "/proc/$$/fd/0" ] || { echo "no /proc/<pid>/fd: the cmd stub cannot see its descriptors" >&2; exit 2; }

# extract <roamd> <dest>: the four functions, each found exactly once, /data/user re-rooted under $ROOT.
extract() {
  local f="$1" dest="$2" fn n
  : > "$dest"
  for fn in pkgname_ok compstate_seal_capture compstate_wait compstate_apply; do
    n=$(grep -c "^${fn}() {\$" "$f")
    if [ "$n" != 1 ]; then echo "EXTRACTION FAILED: ${fn}() found $n times" >&2; return 1; fi
    sed -n "/^${fn}() {\$/,/^}\$/p" "$f" | sed 's#"/data/user/#"$ROOT/data/user/#g' >> "$dest"
  done
  n=$(grep -c '"/data/user' "$dest")
  [ "$n" = 0 ] || { echo "RE-ROOT INCOMPLETE: $n /data/user path(s) left" >&2; return 1; }
}

# The dump. com.car.key: user 11 enabled two receivers and disabled one service, user 12 enabled another; a runtime
# permission line sits at the class lines' depth. com.android.sys is a /system package with a user-11 override.
# com.inst.wait and com.inst.done are installed for user 11 with no override; com.not.here is installed for user 0 only.
dump_full() {
  cat <<'EOF'
Packages:
  Package [com.car.key] (a1b2c3d):
    userId=10123
    pkg=Package{a1b2c3d com.car.key}
    codePath=/data/app/~~Zx0==/com.car.key-Qw1==
    resourcePath=/data/app/~~Zx0==/com.car.key-Qw1==
    flags=[ HAS_CODE ALLOW_CLEAR_USER_DATA ]
    User 0: ceDataInode=0 installed=false hidden=false suspended=false distractionFlags=0 stopped=true notLaunched=true enabled=0 instant=false virtual=false
    User 11: ceDataInode=4411 installed=true hidden=false suspended=false distractionFlags=0 stopped=false notLaunched=false enabled=0 instant=false virtual=false
      gids=[3002, 3003]
      runtime permissions:
        android.permission.BLUETOOTH_CONNECT: granted=true, flags=[ USER_SET ]
      disabledComponents:
        com.car.key.LegacyService
      enabledComponents:
        com.car.key.BootReceiver
        androidx.work.impl.background.systemalarm.RescheduleReceiver
    User 12: ceDataInode=4412 installed=true hidden=false suspended=false distractionFlags=0 stopped=false notLaunched=false enabled=0 instant=false virtual=false
      enabledComponents:
        com.car.key.OtherUserOnly
  Package [com.android.sys] (e4f5a6b):
    userId=1000
    codePath=/system/priv-app/Sys
    flags=[ SYSTEM HAS_CODE ]
    User 11: ceDataInode=5511 installed=true hidden=false suspended=false distractionFlags=0 stopped=false notLaunched=false enabled=0 instant=false virtual=false
      enabledComponents:
        com.android.sys.Thing
  Package [com.inst.wait] (b1b1b1b):
    codePath=/data/app/~~Ab1==/com.inst.wait-Cd2==
    flags=[ HAS_CODE ]
    User 11: ceDataInode=6611 installed=true hidden=false stopped=false notLaunched=false enabled=0
  Package [com.inst.done] (c1c1c1c):
    codePath=/data/app/~~Ef3==/com.inst.done-Gh4==
    flags=[ HAS_CODE ]
    User 11: ceDataInode=7711 installed=true hidden=false stopped=false notLaunched=false enabled=0
  Package [com.not.here] (d1d1d1d):
    codePath=/data/app/~~Ij5==/com.not.here-Kl6==
    flags=[ HAS_CODE ]
    User 0: ceDataInode=8800 installed=true hidden=false stopped=false notLaunched=false enabled=0
    User 11: ceDataInode=0 installed=false hidden=false stopped=true notLaunched=true enabled=0

Hidden system packages:
  Package [com.android.sys] (f0f0f0f):
    codePath=/data/app/~~Mn7==/com.android.sys-Op8==
    User 11: ceDataInode=5511 installed=true
      enabledComponents:
        com.android.sys.Hidden
EOF
}

ALLLOG="$W/all.log"; : > "$ALLLOG"

# suite <roamd> <shell> [quiet] -> 0 iff every check holds under that shell
suite() {
  local sut="$1" sh="$2" quiet="${3:-}" p=0 x=0
  local d; d=$(mktemp -d -p "$W")
  local lib="$d/lib.sh" logf="$d/roam.log" root="$d/root" st="$d/state" fx="$d/fx" pml="$d/pm.log"
  local files="$d/root/data/user/11/com.nowhere.chooser/files" rec want got
  rec="$files/nowhere-compstate"
  ok() { p=$((p+1)); [ -n "$quiet" ] || printf '  ok   [%s] %s\n' "$sh" "$1"; }
  no() { x=$((x+1)); printf '  FAIL [%s] %s\n' "$sh" "$1"; }
  reset() {
    cat "$logf" >> "$ALLLOG" 2>/dev/null
    rm -rf "$fx" "$st" "$files"; mkdir -p "$fx" "$st" "$files"; : > "$logf"; : > "$pml"
  }
  run() {  # run <VAR=val...> -- <function call>
    local envs=""
    while [ "$1" != -- ]; do envs="$envs $1"; shift; done; shift
    # shellcheck disable=SC2086
    env $envs ROOT="$root" FX="$fx" STATE="$st" LOG="$logf" PMLOG="$pml" PATH="$BIN:$PATH" \
      "$sh" -c '. "$1"; shift; "$@"' x "$lib" "$@" </dev/null >/dev/null 2>>"$d/stderr"
  }
  cap() { run "$@" -- compstate_seal_capture "$root/data/user/11" 11; }
  recline() { printf '%s\t%s\t%s\n' "$1" "$2" "$3"; }
  inrec() { grep -qxF -- "$1" "$st/.compdone.11" 2>/dev/null; }
  pmcalls() { grep -E '^(cmd package )?(enable|disable) ' "$pml" 2>/dev/null | LC_ALL=C sort; }

  if ! extract "$sut" "$lib"; then no "extraction"; return 1; fi

  # C1 capture after the grant's apply
  reset; dump_full > "$fx/dump"; : > "$st/.compapplied.11"; echo com.car.key > "$st/.compdone.11"
  recline com.car.key e com.car.key.BootReceiver > "$rec"
  cap
  want=$(printf '%s\n' "$(recline com.car.key d com.car.key.LegacyService)" \
    "$(recline com.car.key e androidx.work.impl.background.systemalarm.RescheduleReceiver)" \
    "$(recline com.car.key e com.car.key.BootReceiver)" | LC_ALL=C sort)
  got=$(cat "$rec" 2>/dev/null)
  if [ "$got" = "$want" ]; then ok "C1 user 11's enabled and disabled components recorded, sorted"; else no "C1 record: $(printf '%s' "$got" | tr '\t\n' ' |')"; fi
  case "$got" in *OtherUserOnly*) no "C1 user 12's component recorded" ;; *) ok "C1 user 12's component not recorded" ;; esac
  case "$got" in *com.android.sys*) no "C1 a /system package recorded" ;; *) ok "C1 a /system package (and its hidden block) not recorded" ;; esac
  case "$got" in *BLUETOOTH*) no "C1 a runtime permission line recorded" ;; *) ok "C1 a runtime permission line not recorded" ;; esac
  if [ "$(ls -l "$rec" 2>/dev/null | cut -c1-10)" = "-rw-------" ]; then ok "C1 mode 600"; else no "C1 mode $(ls -l "$rec" 2>/dev/null | cut -c1-10)"; fi
  if [ ! -e "$rec.tmp" ]; then ok "C1 no temp file left"; else no "C1 temp file left"; fi
  got=$(grep 'compstate: captured for user 11: 3 component(s) of 1 app(s), 0 kept waiting for their apply, 0 malformed (NWP-20261230-06)' "$logf")
  if [ -n "$got" ]; then ok "C1 the counts line"; else no "C1 counts line: $(cat "$logf")"; fi

  # C2 no .compapplied: the record is untouched
  reset; dump_full > "$fx/dump"; echo com.car.key > "$st/.compdone.11"
  recline com.gone.app e com.gone.app.R > "$rec"; cp "$rec" "$d/before"
  cap
  if cmp -s "$rec" "$d/before"; then ok "C2 not applied this session -> record untouched"; else no "C2 record changed: $(cat "$rec" 2>/dev/null)"; fi

  # C3 a failed, empty, header-free or user-free dump: the record is untouched
  local c3 c3ok=yes
  for c3 in rc empty nohdr nouser; do
    reset; : > "$st/.compapplied.11"; echo com.car.key > "$st/.compdone.11"
    recline com.gone.app e com.gone.app.R > "$rec"; cp "$rec" "$d/before"
    case "$c3" in
      rc) dump_full > "$fx/dump"; cap DUMPRC=1 ;;
      empty) cap ;;
      nohdr) printf 'Packages:\nnothing here\n' > "$fx/dump"; cap ;;
      nouser) dump_full | grep -v 'User 11:' > "$fx/dump"; cap ;;
    esac
    cmp -s "$rec" "$d/before" || { c3ok=no; no "C3 ($c3) record changed: $(cat "$rec" 2>/dev/null)"; }
  done
  [ "$c3ok" = yes ] && ok "C3 failed, empty, header-free and user-free dumps keep the record"

  # C4 waiting lines: kept not-installed, unkept not-installed, installed not applied, installed applied
  reset; dump_full > "$fx/dump"; : > "$st/.compapplied.11"; printf 'com.car.key\ncom.inst.done\n' > "$st/.compdone.11"
  { recline com.od.kept e com.od.kept.Boot; recline com.od.gone e com.od.gone.Boot
    recline com.inst.wait e com.inst.wait.Boot; recline com.inst.done e com.inst.done.Boot; } > "$rec"
  printf 'com.od.kept\t1\n' > "$files/nowhere-appkeep"
  cap
  got=$(cat "$rec" 2>/dev/null)
  case "$got" in *com.od.kept.Boot*) ok "C4 a kept On-demand app not installed keeps its line" ;; *) no "C4 kept app's line dropped" ;; esac
  case "$got" in *com.od.gone*) no "C4 an unkept, not-installed app's line kept" ;; *) ok "C4 an unkept, not-installed app's line dropped" ;; esac
  case "$got" in *com.inst.wait.Boot*) ok "C4 an installed app not yet applied keeps its old line" ;; *) no "C4 installed, unapplied app's line dropped" ;; esac
  case "$got" in *com.inst.done*) no "C4 an applied app's old line survived its live state" ;; *) ok "C4 an applied app takes its live state" ;; esac
  got=$(grep 'compstate: captured for user 11: 5 component(s) of 3 app(s), 2 kept waiting for their apply, 0 malformed' "$logf")
  if [ -n "$got" ]; then ok "C4 the counts line"; else no "C4 counts line: $(cat "$logf")"; fi

  # C4b a malformed old line is dropped and counted; nothing left removes the record
  reset; dump_full > "$fx/dump"; : > "$st/.compapplied.11"; printf 'com.inst.done\n' > "$st/.compdone.11"
  { recline com.od.kept x com.od.kept.Boot; recline com.od.kept e 'bad/class'; recline 1bad.pkg e A; } > "$rec"
  printf 'com.od.kept\t1\n1bad.pkg\t1\n' > "$files/nowhere-appkeep"
  dump_full | grep -vE '(Receiver|Service|OtherUserOnly)$' > "$fx/dump"
  cap
  if [ ! -e "$rec" ] && [ ! -e "$rec.tmp" ]; then ok "C4 nothing left removes the record"; else no "C4 record left: $(cat "$rec" 2>/dev/null)"; fi
  got=$(grep 'compstate: nothing to carry for user 11 (3 malformed)' "$logf")
  if [ -n "$got" ]; then ok "C4 malformed lines dropped and counted"; else no "C4 malformed: $(cat "$logf")"; fi

  # C8 the first record
  reset; dump_full > "$fx/dump"; : > "$st/.compapplied.11"
  cap
  got=$(grep -xF "$(recline com.car.key e com.car.key.BootReceiver)" "$rec" 2>/dev/null)
  if [ -n "$got" ]; then ok "C8 no old record: an installed app's enabled receiver recorded as e"; else no "C8 first record: $(cat "$rec" 2>/dev/null)"; fi
  if inrec com.car.key && ! inrec com.inst.wait; then ok "C8 .compdone gains the app whose first lines were written, only it"; else no "C8 .compdone: $(cat "$st/.compdone.11" 2>/dev/null)"; fi

  # C9 repeated seals after a grant that had no record: the second seal reads the app live again (RF-001)
  reset; run -- compstate_apply 11
  sed '/^        androidx.work/d; /^        com.car.key.LegacyService$/d' > "$fx/dump" <<EOF
$(dump_full)
EOF
  cap
  got=$(cat "$rec" 2>/dev/null)
  if [ "$got" = "$(recline com.car.key e com.car.key.BootReceiver)" ]; then ok "C9 the first seal records the first state"; else no "C9 first seal: $(printf '%s' "$got" | tr '\t\n' ' |')"; fi
  sed 's/^        com.car.key.BootReceiver$/        com.car.key.SecondReceiver/' > "$fx/dump" <<EOF
$(dump_full)
EOF
  cap
  want=$(printf '%s\n' "$(recline com.car.key d com.car.key.LegacyService)" \
    "$(recline com.car.key e androidx.work.impl.background.systemalarm.RescheduleReceiver)" \
    "$(recline com.car.key e com.car.key.SecondReceiver)" | LC_ALL=C sort)
  got=$(cat "$rec" 2>/dev/null)
  if [ "$got" = "$want" ]; then ok "C9 a second seal captures a later enabled and disabled change"; else no "C9 second seal: $(printf '%s' "$got" | tr '\t\n' ' |')"; fi
  got=$(grep -c 'captured for user 11: 3 component(s) of 1 app(s), 0 kept waiting for their apply' "$logf")
  if [ "$got" = 1 ]; then ok "C9 the second seal keeps nothing waiting"; else no "C9 counts: $(cat "$logf")"; fi
  # ... while a carried app whose apply has not run still keeps its old lines across the same seals
  reset; : > "$st/.compapplied.11"; dump_full > "$fx/dump"
  recline com.inst.wait e com.inst.wait.Boot > "$rec"
  cap; cap
  got=$(grep -xF "$(recline com.inst.wait e com.inst.wait.Boot)" "$rec" 2>/dev/null)
  if [ -n "$got" ] && ! inrec com.inst.wait; then ok "C9 a carried app not yet applied keeps its lines over repeated seals"; else no "C9 carried app: $(cat "$rec" 2>/dev/null)"; fi

  # C10 a malformed live class is dropped and counted, never joined into a valid one (RF-002)
  reset; : > "$st/.compapplied.11"
  sed 's/^        com.car.key.BootReceiver$/        com.car.key.Bad Class/' > "$fx/dump" <<EOF
$(dump_full)
EOF
  cap
  got=$(grep -E 'BadClass|Bad Class' "$rec" 2>/dev/null)
  if [ -z "$got" ]; then ok "C10 a class with a blank inside is not recorded, joined or not"; else no "C10 recorded: $(printf '%s' "$got" | tr '\t' ' ')"; fi
  got=$(grep 'captured for user 11: 2 component(s) of 1 app(s), 0 kept waiting for their apply, 1 malformed' "$logf")
  if [ -n "$got" ]; then ok "C10 the malformed live class counted"; else no "C10 counts: $(cat "$logf")"; fi

  # C5 apply at the grant
  reset; printf 'com.car.key\ncom.other\n' > "$fx/pkgs"
  { recline com.car.key d com.car.key.LegacyService; recline com.car.key e 'com.car.key.Boot$Receiver'
    recline com.not.inst e com.not.inst.Boot; } > "$rec"
  run -- compstate_apply 11
  want=$(printf '%s\n' "cmd package disable --user 11 com.car.key/com.car.key.LegacyService" 'cmd package enable --user 11 com.car.key/com.car.key.Boot$Receiver' | LC_ALL=C sort)
  if [ "$(pmcalls)" = "$want" ]; then ok "C5 cmd package enable/disable argv exactly as recorded, installed packages only"; else no "C5 calls: $(pmcalls | tr '\n' '|')"; fi
  got=$(grep -c '^list packages --user 11$' "$pml")
  if [ "$got" = 1 ]; then ok "C5 one listing, without -a"; else no "C5 listing calls: $(cat "$pml" | tr '\n' '|')"; fi
  if inrec com.car.key && ! inrec com.not.inst; then ok "C5 .compdone gains the fully applied package only"; else no "C5 .compdone: $(cat "$st/.compdone.11" 2>/dev/null)"; fi
  if [ -e "$st/.compapplied.11" ]; then ok "C5 .compapplied written"; else no "C5 .compapplied missing"; fi
  got=$(grep 'compstate: applied for user 11: 2 set, 0 failed, 1 skipped not installed (NWP-20261230-06)' "$logf")
  if [ -n "$got" ]; then ok "C5 the counts line"; else no "C5 counts line: $(cat "$logf")"; fi
  # an answer without `new state:` fails the call
  reset; printf 'com.car.key\n' > "$fx/pkgs"; recline com.car.key e com.car.key.BootReceiver > "$rec"
  run PMMODE=noword -- compstate_apply 11
  if [ ! -e "$st/.compapplied.11" ] && ! inrec com.car.key; then ok "C5 a zero exit without new state: fails, no marker, not recorded"; else no "C5 noword marked"; fi
  got=$(grep 'compstate: applied for user 11: 0 set, 1 failed, 0 skipped' "$logf")
  if [ -n "$got" ]; then ok "C5 the failed call counted"; else no "C5 failed count: $(cat "$logf")"; fi
  # one package failing does not stop another from being recorded
  reset; printf 'com.car.key\ncom.b.app\n' > "$fx/pkgs"
  { recline com.b.app e com.b.app.K; recline com.car.key e com.car.key.BootReceiver; } > "$rec"
  run PMFAIL=com.b.app -- compstate_apply 11
  if inrec com.car.key && ! inrec com.b.app && [ ! -e "$st/.compapplied.11" ]; then ok "C5 a failing package is not recorded, the other is, no marker"; else no "C5 mixed: $(cat "$st/.compdone.11" 2>/dev/null)"; fi
  # no record: the grant marks, nothing runs
  reset; run -- compstate_apply 11
  if [ -e "$st/.compapplied.11" ] && [ ! -s "$pml" ]; then ok "C5 no record: marked, no call"; else no "C5 no record"; fi

  # C6 a pkg call: that package only, once per session
  reset; printf 'com.car.key\ncom.b.app\n' > "$fx/pkgs"
  { recline com.b.app d com.b.app.Old; recline com.b.app e com.b.app.Boot; recline com.car.key e com.car.key.BootReceiver; } > "$rec"
  run -- compstate_apply 11 com.b.app
  want=$(printf '%s\n' "cmd package disable --user 11 com.b.app/com.b.app.Old" "cmd package enable --user 11 com.b.app/com.b.app.Boot" | LC_ALL=C sort)
  if [ "$(pmcalls)" = "$want" ]; then ok "C6 a pkg call sets that package's components only"; else no "C6 calls: $(pmcalls | tr '\n' '|')"; fi
  got=$(grep -c '^list' "$pml")
  if [ "$got" = 0 ]; then ok "C6 a pkg call takes no listing"; else no "C6 listing taken"; fi
  if inrec com.b.app && ! inrec com.car.key && [ ! -e "$st/.compapplied.11" ]; then ok "C6 .compdone gains the package, no .compapplied"; else no "C6 records"; fi
  : > "$pml"
  run -- compstate_apply 11 com.b.app
  if [ ! -s "$pml" ]; then ok "C6 a second run this session makes no call"; else no "C6 second run called: $(cat "$pml" | tr '\n' '|')"; fi
  # a failed pkg call is not recorded, so a later heal retries
  reset; recline com.b.app e com.b.app.Boot > "$rec"
  run PMMODE=noword -- compstate_apply 11 com.b.app
  if ! inrec com.b.app; then ok "C6 a failed pkg call is not recorded"; else no "C6 failed pkg call recorded"; fi

  # C11 nine components of one app: a full batch of eight, then the ninth
  local k
  reset; printf 'com.car.key\n' > "$fx/pkgs"
  for k in 1 2 3 4 5 6 7 8 9; do recline com.car.key e "com.car.key.K$k"; done > "$rec"
  run HOLD=com.car.key/com.car.key.K1 LATE=com.car.key/com.car.key.K9 -- compstate_apply 11
  got=$(awk '/^cmd package / { n++ } /^end / { print n + 0; exit }' "$pml")
  if [ "${got:-0}" -ge 2 ] && [ "${got:-0}" -le 8 ]; then ok "C11 2 to 8 calls start before the first one ends"; else no "C11 ${got:-no} call(s) started before the first one ended"; fi
  got=$(grep 'compstate: applied for user 11: 9 set, 0 failed, 0 skipped' "$logf")
  if [ -n "$got" ]; then ok "C11 all nine counted, the ninth too"; else no "C11 counts: $(cat "$logf")"; fi
  if inrec com.car.key; then ok "C11 the app is in .compdone"; else no "C11 .compdone: $(cat "$st/.compdone.11" 2>/dev/null)"; fi

  # C12 nine components of two apps, one failed answer: it is charged to its own app, not to the one read last
  reset; printf 'com.car.key\ncom.b.app\n' > "$fx/pkgs"
  { for k in 1 2 3 4; do recline com.b.app d "com.b.app.K$k"; done
    for k in 1 2 3 4 5; do recline com.car.key e "com.car.key.K$k"; done; } > "$rec"
  run NOWORD=com.b.app/com.b.app.K2 -- compstate_apply 11
  got=$(grep 'compstate: applied for user 11: 8 set, 1 failed, 0 skipped' "$logf")
  if [ -n "$got" ]; then ok "C12 eight set, one failed"; else no "C12 counts: $(cat "$logf")"; fi
  if inrec com.car.key && ! inrec com.b.app; then ok "C12 only the failed call's own app stays out of .compdone"; else no "C12 .compdone: $(cat "$st/.compdone.11" 2>/dev/null)"; fi
  if [ ! -e "$st/.compapplied.11" ]; then ok "C12 no .compapplied"; else no "C12 .compapplied written"; fi

  # C7 no log line names a package or a class (every case's log above, and this one)
  reset
  got=$(grep -E 'com\.|androidx|Receiver|Service|Boot|Legacy' "$ALLLOG")
  if [ -z "$got" ]; then ok "C7 no log line names a package or a class"; else no "C7 a log line names one: $(printf '%s' "$got" | head -n 1)"; fi
  : > "$ALLLOG"

  # H1-H6 the hooks
  local h hn=0
  for h in '^    compstate_seal_capture "\$USERDIR" "\$uid"  #' '^      compstate_apply "\$uid"  #' \
    '^      compstate_apply "\$uid" "\$pkg"  #' '^    rm -f "\$STATE/\.compapplied\.\$uid" 2>/dev/null' \
    '^      rm -f "\$STATE/\.compdone\.\$uid" 2>>"\$LOG"' '"\$STATE/\.a11ydone\.\$uid" "\$STATE/\.compdone\.\$uid" "\$STATE/\.autofilldone'; do
    hn=$((hn+1))
    if [ "$(grep -cE -- "$h" "$sut")" = 1 ]; then ok "H$hn hook present"; else no "H$hn hook missing: $h"; fi
  done
  got=$(awk '/^    autofill_seal_capture "\$USERDIR"/ { a = NR } /^    compstate_seal_capture "\$USERDIR"/ { b = NR } END { print (a && b == a + 1) }' "$sut")
  [ "$got" = 1 ] && ok "H1 the capture follows autofill_seal_capture" || no "H1 capture order"
  got=$(awk '/^      a11y_apply "\$uid"  #/ { a = NR } /^      compstate_apply "\$uid"  #/ { b = NR } END { print (a && b == a + 1) }' "$sut")
  [ "$got" = 1 ] && ok "H2 the grant's apply follows a11y_apply" || no "H2 grant order"
  # NWP-20270107-34: the _odt12 stamp, in exactly this form, may stand between the two
  got=$(awk '$0 == "      _odt12=$(_ms 2>/dev/null)" { next } { n++ } /^      autofill_apply "\$uid" "\$pkg"/ { a = n } /^      compstate_apply "\$uid" "\$pkg"/ { b = n } END { print (a && b == a + 1) }' "$sut")
  [ "$got" = 1 ] && ok "H3 the odrestore apply follows autofill_apply" || no "H3 odrestore order"
  got=$(sed -n '/^compstate_wait() {$/,/^}$/p; /^compstate_apply() {$/,/^}$/p' "$sut" | sed -E 's/(^|[[:space:]])#.*$//' \
    | grep -E '(^|[^[:alnum:]_-])wait[[:space:]]*($|[;&|)0-9<>])')
  if [ -z "$got" ]; then ok "H7 no bare wait"; else no "H7 a bare wait: $got"; fi

  [ -n "$quiet" ] || echo "  [$sh] $p passed, $x failed"
  rm -rf "$d"
  [ "$x" = 0 ]
}

RC=0
for sh in $SHELLS; do
  echo "== $sh =="
  suite "$SUT" "$sh" || RC=1
done

if [ "$MUTATE" = no ]; then echo; [ "$RC" = 0 ] && echo "suite passed" || echo "suite FAILED"; exit $RC; fi
[ "$RC" = 0 ] || { echo; echo "suite already failing -- fix that before mutating"; exit $RC; }

echo; echo "== mutations (each MUST be convicted under every shell) =="
MRC=0
# mutant <label> <function> <old> <new> [<old> <new>...]: exact text replaced once inside <function>'s body. A mutant
# that does not apply (text not found exactly once, or no change) is NOT a conviction, and neither is a failure outside
# the cases the label names in its last parentheses: each of them must have a FAIL line under each shell.
mutant() {
  local label="$1" fn="$2" m sh out c cases missing; shift 2
  cases=${label##*\(}; cases=${cases%%)*}; cases=${cases//,/}
  m=$(mktemp -p "$W")
  if ! python3 - "$SUT" "$m" "$fn" "$@" <<'PY'
import sys
src, dst, fn = sys.argv[1], sys.argv[2], sys.argv[3]
pairs = sys.argv[4:]
s = open(src).read()
start = s.find("\n" + fn + "() {\n")
end = s.find("\n}\n", start)
if start < 0 or end < 0:
    sys.exit(1)
body = s[start:end]
for i in range(0, len(pairs), 2):
    if body.count(pairs[i]) != 1:
        sys.exit(1)
    body = body.replace(pairs[i], pairs[i + 1])
out = s[:start] + body + s[end:]
if out == s:
    sys.exit(1)
open(dst, "w").write(out)
PY
  then
    printf '  ⚠ NOT APPLIED  %s -- text not found once or no change; NOT a conviction\n' "$label"; MRC=1; rm -f "$m"; return
  fi
  for sh in $SHELLS; do
    out=$(suite "$m" "$sh" quiet); missing=""
    for c in $cases; do case "$out" in *"  FAIL [$sh] $c "*) ;; *) missing="$missing $c" ;; esac; done
    if [ -n "$missing" ] || [ -z "$cases" ]; then printf '  ⚠ SURVIVED  %s [%s]: no failure in%s\n' "$label" "$sh" "$missing"; MRC=1; else printf '  convicted   %s [%s]\n' "$label" "$sh"; fi
  done
  rm -f "$m"
}
mutant "X1 the capture's .compapplied check removed (C2)" compstate_seal_capture \
  'if [ ! -e "$STATE/.compapplied.$_uid" ]; then' 'if false; then'
mutant "X2 the uid filter dropped (C1)" compstate_seal_capture \
  'inu = (n == uid)' 'inu = 1'
mutant "X3 live state taken without .compdone (C4)" compstate_seal_capture \
  'if ((p in old) && !(p in done)) continue' 'if (0) continue'
mutant "X4 the success test reads the exit only (C5, C12)" compstate_apply \
  'case "$_o" in *"new state: $_w"*) exit 0 ;; esac' 'exit 0'
mutant "X5 the once-per-session record ignored (C6)" compstate_apply \
  'grep -qxF -- "$_only" "$_rec" 2>/dev/null; then' 'false; then' \
  '_done="$_nl$(cat "$_rec" 2>/dev/null)$_nl"' '_done=""'
mutant "X6 a log line prints the package (C7)" compstate_apply \
  'applied for user $_uid: $_na set' 'applied for user $_uid ($_hit): $_na set'
mutant "X7 the /data/app filter dropped (C1)" compstate_seal_capture \
  'if (index(cp[p], "/data/app/") != 1 || !(p in inst)) continue' 'if (!(p in inst)) continue'
mutant "X8 live requires .compdone even with no old lines (C8)" compstate_seal_capture \
  'if ((p in old) && !(p in done)) continue' 'if (!(p in done)) continue'
mutant "X9 the capture does not mark an app's first lines this session's own (C9)" compstate_seal_capture \
  '*) _newp="$_newp$_p " ;;' '*) : ;;'
mutant "X10 blanks inside a live class line removed before the check (C10)" compstate_seal_capture \
  'sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s)' 'gsub(/[ \t\r]/, "", s)'
# NWP-20270107-34: the batches
mutant "X11 the last jobs not waited for (C11)" compstate_apply \
  "$(printf '\nEOT\n  compstate_wait\n')" "$(printf '\nEOT\n  :\n')"
mutant "X12 one call at a time (C11)" compstate_apply '[ "$_qn" -lt 8 ]' '[ "$_qn" -lt 1 ]'
mutant "X13 no limit (C11)" compstate_apply '[ "$_qn" -lt 8 ]' '[ "$_qn" -lt 800 ]'
mutant "X14 what wait returns not used (C5, C12)" compstate_wait \
  'if wait "${_j%%:*}" 2>/dev/null; then' 'wait "${_j%%:*}" 2>/dev/null; if :; then'
mutant "X15 a failure charged to the package read last (C12)" compstate_wait '${_j#*:}' '$_p'
mutant "X16 pm is back (C5)" compstate_apply 'cmd package "$_v"' 'pm "$_v"'
mutant "X17 the answer sent to a file (C5)" compstate_apply \
  '</dev/null 2>&1) || exit 1' '</dev/null >"$STATE/.ans.$_c" 2>&1; _r=$?; cat "$STATE/.ans.$_c"; exit "$_r") || exit 1'
mutant "X18 a bare wait before the jobs are read (H7)" compstate_wait 'for _j in $_q; do' 'wait; for _j in $_q; do'
echo; [ "$MRC" = 0 ] && echo "all mutations convicted" || echo "⚠ a mutation survived or did not apply"
exit $MRC
