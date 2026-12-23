#!/usr/bin/env bash
# test-backup-join.sh [--mutate] -- a Back up now tap during a running save joins it, and a stamped tap during a save
# from before the reconnect queues exactly one more (NWP-20261201-07). NWP-20261230-25: a tap refused at the
# dispatcher's session lock during a live roaming session queues one Back up now (TestBackupQueue*). Plain: the join
# and queue tests. NWP-20270101-03: a queued save waits while the sign-in's converge settle is pending for its user,
# at most convergeSettleHoldMax past the settle's deadline (TestQueuedSave*Settle*; Q1-Q3 mutate boot_wake.go's
# convergeSettleHeld and its check in runQueuedSave). NWP-20270102-22 (RF-008): a save dispatched since the waiter was
# armed, announced at or after its second, drops the waiter even when it ended between two ticks (o-q); it is the
# only newer-save rule, so a save that ran at the arm never drops the waiter, and the reply carries the waiter's base
# beside its second for the chooser's same rule (RF-009, r-t). --mutate applies each mutant to backup_join.go, boot_wake.go or
# main.go in place (pristine copies live in one temp root, restored after every mutant and on exit) and runs the new
# tests; each must be CONVICTED by the named `--- FAIL`. A mutant that fails to apply or to compile counts as a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
FILES=(backup_join.go boot_wake.go main.go)
restore() {
  local f
  for f in "${FILES[@]}"; do [ -f "$W/$f" ] && cp -f "$W/$f" "$f"; done
  return 0
}
trap 'restore; rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"

NEW='TestParseBackupAfter|TestReadBackupAfter|TestQueueFollowUp|TestQueuedSave|TestStartQueuedBackup|TestBackupJoin|TestBackupQueue'
out=$(go test -count=1 -timeout 300s -run "$NEW|TestBackupBusyReason|TestHandleBackupLogsItsRefusal" . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

# The copies are verified byte for byte before any mutant: a failed copy must never be restored over a source file.
for f in "${FILES[@]}"; do
  if ! cp "$f" "$W/$f" || ! cmp -s "$f" "$W/$f"; then
    rm -f "$W/$f"
    echo "  BROKEN    could not back up $f -- nothing mutated" >&2
    exit 2
  fi
done
fails=0
# mutin <file> <label> <old-literal> <new-literal> <convicting test>...
mutin() {
  local file="$1" label="$2" old="$3" new="$4" res want
  shift 4
  python3 - "$file" "$old" "$new" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); restore; return; }
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1:
    sys.exit(1)
open(p, 'w').write(s.replace(old, new))
PY
  res=$(go test -count=1 -timeout 120s -run "$NEW" . 2>&1)
  if [[ "$res" == *'[build failed]'* ]]; then echo "  BROKEN    $label -- did not compile"; fails=$((fails+1))
  else
    for want in "$@"; do
      if [[ "$res" == *"--- FAIL: $want"* ]]; then echo "  convicted $label by $want"
      else echo "  SURVIVED  $label -- no --- FAIL: $want"; fails=$((fails+1)); fi
    done
  fi
  restore
}
# mut <label> <old-literal> <new-literal> <convicting test>...: a mutant of backup_join.go.
mut() { mutin backup_join.go "$@"; }
mut "a the predates check dropped" $'return runAt.IsZero() || runAt.Unix() < after' $'return true' TestQueueFollowUp TestBackupJoinNewerRunQueuesNothing
mut "b the armed check dropped" $'strings.HasPrefix(kind, "logoff") || armed {' $'strings.HasPrefix(kind, "logoff") {' TestBackupJoinSixTapsOneFollowUp
mut "c the logoff DROP removed" $'\tcase strings.HasPrefix(kind, "logoff"):\n\t\treturn queuedDropSignOut\n' '' TestQueuedSaveStep TestQueuedSaveDropsOnSignOut
mut "d the landed DROP removed" $'\tcase landed >= after:\n\t\treturn queuedDropLanded\n' '' TestQueuedSaveStep
mut "e the read deadline removed" $'\tconn.SetReadDeadline(time.Now().Add(backupAfterWait))\n' '' TestReadBackupAfter
mut "f digits accepted without the AFTER prefix" $'digits, ok := strings.CutPrefix(strings.TrimSpace(line), "AFTER ")' $'digits, ok := strings.TrimPrefix(strings.TrimSpace(line), "AFTER "), true' TestParseBackupAfter
mut "g a BUSY start ends the waiter" $'case strings.HasPrefix(reply, "BUSY"):\n\t\t\t\tcontinue' $'case strings.HasPrefix(reply, "BUSY"):\n\t\t\t\treturn' TestQueuedSaveWaitsOnBusyStart
# NWP-20261230-25: the session-lock queue.
mut "h the session-lock arm ignores queuedSaveArmed" $'\tarmed := queuedSaveArmed\n\tif !armed {\n' $'\tarmed := false\n\tif !armed {\n' TestBackupQueueAtSessionLockQueuesOne
mut "i the session-lock waiter's after is zero" $'\t\tqueuedSaveAfter = now.Unix()\n' $'\t\tqueuedSaveAfter = 0\n' TestBackupQueueAtSessionLockQueuesOne
mut "j the session-lock goSafe start removed" $'\tgoSafe("queued-backup", func() { runQueuedSave(dest, uid, after, "session-lock") })\n' $'\t_ = after\n' TestBackupQueueAtSessionLockQueuesOne
mutin main.go "k the queued arm replies a bare BUSY" $'fmt.Fprintf(conn, "BUSY session-lock-queued\\nafter %d base %d\\n", after, base)' $'_, _ = after, base; fmt.Fprint(conn, "BUSY\\n")' TestBackupQueueAtSessionLockQueuesOne
# NWP-20270102-22 (RF-006): the reply carries the running waiter's own second.
mutin main.go "l the queued reply drops its after line" $'fmt.Fprintf(conn, "BUSY session-lock-queued\\nafter %d base %d\\n", after, base)' $'_, _ = after, base; fmt.Fprint(conn, "BUSY session-lock-queued\\n")' TestBackupQueueAtSessionLockQueuesOne
mut "m an already-queued tap answers its own second" $'\tafter, base = queuedSaveAfter, queuedSaveBase\n' $'\tafter, base = now.Unix(), queuedSaveBase\n' TestBackupQueueAtSessionLockCarriesTheWaitersSecond
mut "n a join that queues does not record its second" $'\t\tqueuedSaveAfter = after\n' '' TestBackupQueueAtSessionLockCarriesTheWaitersSecond
# NWP-20270102-22 (RF-008): a save dispatched since the arm drops the waiter, also when it ended between two ticks.
mut "o the dispatched-since-the-arm DROP removed" $'\tcase lastStart > base && lastStart >= after:\n\t\treturn queuedDropNewerSave\n' '' TestQueuedSaveStep TestQueuedSaveDropsForASaveThatEndedBetweenTicks
mut "p a dispatch before the arm counts" $'case lastStart > base && lastStart >= after:' $'case lastStart >= base && lastStart >= after:' TestQueuedSaveStep TestQueuedSaveStartsAfterAnOlderFailureInItsSecond
mut "q the session-lock arm records no base" $'queuedSaveAfter = now.Unix()\n\t\tqueuedSaveBase = lastSealStartedAt.Load()' $'queuedSaveAfter = now.Unix()\n\t\tqueuedSaveBase = 0' TestQueuedSaveStartsAfterAnOlderFailureInItsSecond
# NWP-20270102-22 (RF-008, RF-009): no rule on the live run, and the waiter's base on the reply.
mut "r the live-run newer-save rule restored" $'\tcase lastStart > base && lastStart >= after:\n' $'\tcase kind != "" && !runAt.IsZero() && runAt.Unix() >= after && now.Sub(runAt) <= sealRunExpiry:\n\t\treturn queuedDropNewerSave\n\tcase lastStart > base && lastStart >= after:\n' TestQueuedSaveStep TestQueuedSaveStartsAfterARunningSameSecondSaveFails
mutin main.go "s the queued reply drops its base" $'fmt.Fprintf(conn, "BUSY session-lock-queued\\nafter %d base %d\\n", after, base)' $'_ = base; fmt.Fprintf(conn, "BUSY session-lock-queued\\nafter %d\\n", after)' TestBackupQueueAtSessionLockQueuesOne
mut "t an already-queued tap answers lastStart as its base" $'\tafter, base = queuedSaveAfter, queuedSaveBase\n' $'\tafter, base = queuedSaveAfter, lastSealStartedAt.Load()\n' TestBackupQueueAtSessionLockCarriesTheWaitersSecond
# NWP-20270101-03: the settle hold.
mut "Q1 the hold check removed" $'\t\t\tif convergeSettleHeld(armedUID, now) {' $'\t\t\tif false {' TestQueuedSaveWaitsForTheSettle
mutin boot_wake.go "Q2 the uid compare removed" $'return s.running && s.uid == uid && now.Before' $'return s.running && now.Before' TestQueuedSaveSettleOfAnotherUserDoesNotHold
mutin boot_wake.go "Q3 the bound removed" $'return s.running && s.uid == uid && now.Before(s.due.Add(convergeSettleHoldMax))' $'return s.running && s.uid == uid' TestQueuedSaveSettleHoldIsBounded
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
