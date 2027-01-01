#!/usr/bin/env bash
# test-rec-base.sh [--mutate] -- NWP-20261217-05 (slice 3 of docs/multi-device-convergence.md: the call log's K2
# identity, its base table and the #rec size measurement, behind NOWHERE_CONVERGE).
#
# Go: `go test -run 'RecBase|SigninSummary|RecSet|RecPlan|RecDel|RecSms|RecMms|RecWire|RecContact|RecEvent|RecTextPlan|RecVerdict|RecTextSet|RecEventSet|RecContactDigest|RecContactVerdict|RecMint|RecRecordWire'` (rec_base_test.go, signin_summary_test.go, and since
# NWP-20261223-01 rec_call_test.go: rec_call.go's `#rec` call record set v1 and the call log's merge-in plan, pure
# functions nothing calls yet, rec_del_test.go).
# NWP-20261223-02: rec_del.go, the call log's deletion record (§7.3, §7.4; pure functions, nothing calls them):
# rec_del_test.go's TestRecDel* run here, and E1-E8 mutate rec_del.go through the same mut().
# NWP-20261224-02: rec_sms.go, the SMS and MMS K2 identities, their two base tables and the measurement (slice 4):
# rec_sms_test.go's TestRecSms* run here, and F1-F7 mutate rec_sms.go (F7 rec_base.go's kind check) through the same
# mut(): F1 date_sent out of the SMS id, F2 msg_box out of the m_id branch (TestRecSmsIdentity's vectors); F3 the
# fallback for every MMS (TestRecSmsFallback); F4 the end count not checked (TestRecSmsStrict); F5 a failure keeps the
# old tables (TestRecSmsStrict, and again TestRecSmsEmpty); F6 a body in the stdout line (TestRecSmsNoNames); F7 the
# kind sms refused (TestRecSmsRun).
# NWP-20261225-06: rec_contact.go, the contacts C1 identity, its base table and the measurement (slice 5's agent half):
# rec_contact_test.go's TestRecContact* run here (Q1 Identity, Q2 Version: since NWP-20261227-03 a version change
# moves neither the id nor the digest, Q3 LeftOut, Q4 Strict, Q5 Off, Q6 Run, Q7
# Empty, Q8 NoNames; signin_summary_test.go's TestSigninSummaryRecContact reads the keys), and D1-D6 mutate
# rec_contact.go through the same mut(): D1 the nid left out of the id (TestRecContactIdentity); D2 `+` rows put in
# the table, D3 deleted rows kept (TestRecContactLeftOut); D4 the end count not checked (TestRecContactStrict); D5 a
# failed parse keeps the old table (TestRecContactStrict, and again TestRecContactEmpty); D6 an id in the stdout line
# (TestRecContactNoNames).
# NWP-20261227-03: the contact value two phones can compare (§8.2): rec_contact.go reads contacts-rows' d lines and
# keys a digest over them, the contact table is v 2 by digest, and rec_verdict.go's recContactVerdict is the contact
# instance. TestRecContactDigestStable, TestRecContactParseD, TestRecContactBaseV2 and TestRecContactVerdict run here,
# and M1-M5 mutate rec_contact.go and rec_verdict.go through the same mut(): M1 the version hashed into the digest, M2
# the d lines left out of it (TestRecContactDigestStable); M3 a d line before any c line skipped, not refused
# (TestRecContactParseD); M4 the table written as v 1 (TestRecContactBaseV2); M5 recContactVerdict accepts a v 1 table
# (TestRecContactVerdict). D4's anchor is the count check after the tagged parse.
# NWP-20270108-33: every go test here gets GO_TIMEOUT (30 minutes), not go's own 10. A run past it is TIMED-OUT, never a
# conviction and apart from BROKEN; --mutate first proves that verdict on a 1 ms run and on three fixed strings.
# roamd: rec_base_call is extracted BY NAME from nowhere_roamd.sh and run under every shell found among bash, sh, dash
# and mksh, with nowhere_db_fix, cp and $AGENT stubbed:
#   R1 off (NOWHERE_CONVERGE unset, 0 or another word): nothing runs, no line, no stage
#   R2 on (measure, 1): the tool reads the staged copy (db and -wal), the agent gets its rows, the stage is gone after,
#      and roamd logs `rc=<n>`; an agent exit 3 is logged and the helper still returns 0
#   R3 no tool: `unread no-tool`, the agent runs on an empty stdin (it removes the earlier table), no stage
#   R4 no db: `unread no-db`, likewise
#   R5 the call site: once, after the mms-remap block's `fi`, inside `if [ -z "$_innet" ]`, in the foreground (no `&`)
# NWP-20261224-04 (slice 4): rec_base_sms is extracted BY NAME too and run the same way (the tool answers `sms-rows`):
#   S1 off (unset, 0 or another word): nothing runs, no line, no stage
#   S2 on (measure, 1), a CE db and its -wal: the tool reads the staged copy, the agent gets kind `sms` and the rows, the
#      stage is gone, roamd logs `rc=0 db=ce`, name, pass and uid are unchanged; an agent exit 3 is logged and the
#      helper returns 0; with a CE and a DE db, the CE one is read
#   S3 only a DE db: the DE copy is read, `db=de`
#   S4 no db: `unread no-db db=none`, the agent runs on an empty stdin
#   S5 no tool: `unread no-tool db=ce`, likewise
#   S6 the call site (checked with R5): once, on the line after `rec_base_call "$uid"`, in the foreground
#   S7 a failed copy of the db or of its -wal: `unread copy db=ce`, the agent runs on an empty stdin, no stage
# NWP-20261225-06 (slice 5): rec_base_contact is extracted BY NAME too and run the same way (the tool answers
# `contacts-rows`; the db is CE only, /data/user/<uid>):
#   H1 off (unset, 0 or another word): nothing runs, no line, no stage
#   H2 on (measure, 1), the db and its -wal: the tool reads the staged copy, the agent gets kind `contact` and the rows,
#      the stage is gone, roamd logs `rc=0`, name, pass and uid are unchanged; an agent exit 3 is logged and the helper
#      returns 0
#   H3 no db, no tool, a failed copy of the db or of its -wal: `unread no-db|no-tool|copy`, the agent runs on an empty
#      stdin, no stage
#   H4 the call site (checked with R5 and S6): once, after `rec_base_sms "$uid"` and before the block's `fi`, in the
#      foreground. Between the two, the check accepts only `rec_base_contact "$uid"` and `rec_base_event "$uid"` (slice
#      5's calendar half), each once.
# NWP-20261218-05: the sign-in region from `DEDIR="/data/user_de/$uid"` (the #de wait) to the `fi` after the call is
# extracted BY TEXT and run with the real rec_base_call, the #de restore stubbed: the stub places calllog.db (and its
# -wal) only when the restore ENDS. NWP-20261201-47: calllog.db is CE data (/data/user/<uid>), placed for real by the
# vault restore before this region; placing it at the CE path only when the #de restore ends is the latest it could
# land, so the order the cases pin still holds for it. Lane D's job ends only after the region's first `_ms` (the one its wait makes), so
# no sleep decides the order. The real agent (built from this tree) answers an empty stdin; a stub agent answers rows
# (it records them and writes the summary line as recBaseSummaryAppend does; TestRecBaseSummary pins the real writer).
#   G1 lane D (measure): the #de restore ends, the DE reown runs, THEN the tool reads the db: the agent gets its row,
#      the summary holds `v=1 recbase kind=call rows=1`, roamd logs rc=0, the stage is gone
#   G2 no lane D (1): the foreground #de restore; likewise
#   G3 no call log in the profile: ONE roamd reason, `unread no-db`, and the agent's line `unread empty`, no
#      `unread parse`
#   G4 off (unset): no rec-base call, no recbase line, no summary
#   NWP-20261224-04: the region runs the real rec_base_sms too (a stub agent answers kind sms, with or without rows):
#   G1 and G2 also pin that the call log is read before the SMS db, after the DE reown, and that roamd logs
#   `rec base sms: rc=0 db=ce`; G3 that the SMS helper says `unread no-db db=none`; G4 that neither helper ran.
# NWP-20261225-04 (slice 3 wired, roamd half; §10 row 3): with NOWHERE_CONVERGE=1 only, rec_base_call restores
# `<name>#rec` into $STATE/recset first and hands rec-base NOWHERE_REC_SET and NOWHERE_REC_SET_RC; measure is unchanged:
#   K1 mode 1: the #rec restore runs before the rec-base pipe, rec-base gets both variables (a restore exit 7 gives
#      NOWHERE_REC_SET_RC=7, on the rows pipe and on the empty stdin), the line ends ` set=7`, the stage is gone
#   K2 measure: no restore, no NOWHERE_REC_* variable, and the line is today's, byte for byte
#   R2 and R4 under mode 1 expect ` set=0`; G2 (mode 1) runs the #rec restore before the call log is read (the region's
#   stub agent places the db only for the #de restore, so G1-G4 keep their order)
# rec_save_call is extracted BY NAME and run the same way (cp, the tool and $AGENT stubbed; uid=7 set):
#   L1 off (unset, 0, measure, another word): nothing runs, no line
#   L2 publish (rec-save 0 and out/call.set): restore #rec into in/, the rows, rec-save with NOWHERE_REC_SET,
#      NOWHERE_REC_SET_RC and an empty NOWHERE_REC_OUT, the push of out/ as #rec with both carry flags pinned 0, then
#      the commit; the line `set=0 rc=0 push=0 commit=0`; a restore exit 5 reaches rec-save as NOWHERE_REC_SET_RC=5
#   L3 rec-save 3 (out/call.set present), 1, or 0 with no call.set: no push, no commit, `push=- commit=-`
#   L4 the push fails (4): no commit, `push=4 commit=-`
#   L5 no db, no tool, a failed copy of the db or the -wal: `unread <class>`, no rec-save, no push
#   L6 after every case: the stage is gone, name, pass and uid are unchanged, the helper returns 0
#   L7 the call site in `out`, statically: once, on the line after the `_ce_end=` line that follows `_push vault`,
#      guarded by `$stopped`, in the foreground
#   NWP-20261225-06: the region now reaches `rec_base_contact "$uid"`; grun stubs it (H1-H4 cover the helper), so
#   G1-G4 are unchanged.
# --mutate: each mutant must be CONVICTED by the test or roamd case(s) named for it, a roamd mutant under EVERY shell;
# one that does not apply, does not compile, or fails only another test counts as a failure. Go mutants go in through `go test -overlay`, so the source
# tree is never edited. B2 drops only the uvarint length and keeps the class byte: the fields still frame apart, so
# TestRecBaseIdentity convicts it through its independent vector (the id and digest built byte by byte in the test).
# C1-C7 (NWP-20261223-01) mutate rec_call.go, each convicted by its own subtest: C1 the version check gone, C2 the id
# not re-derived, C3 the count bound gone (TestRecSetDecode/version, /identity, /count); C4 an INSERT of a call a live
# row holds, C5 an INSERT of a deleted call, C6 the flag OR made AND (TestRecPlanCall/live_and_remote,
# /deleted_remote, /remote_read); C7 the encoder's sort gone (TestRecSetEncode/golden).
# NWP-20261224-04, rec_base_sms (ssmut) and the region (rmut): V1 the flag case removed (S1, G4); V2 the stage kept
# (S2); V3 the DE fallback removed (S3); V4 the agent skipped with no db (S4); V5 the SMS call before rec_base_call (G1);
# V6 `db=` dropped from the line (S2).
# NWP-20261225-03 (slice 3 wired, the agent half): rec_wire.go, the sign-in plan, GET-REC-PLAN and REC-PLAN-DONE,
# rec-save call and rec-save commit: rec_wire_test.go's TestRecWire* run here (W1 Signin, W2 Gates, W3 Daemon, W4 Save,
# W5 Bound, W6 Unchanged, W7 Commit, W8 NoNames, W9 LocalOnly), and P1-P9 mutate rec_wire.go through the same mut():
# P1 the remote deletion set not passed to the plan (W1); P2 the plan written with NOWHERE_REC_SET_RC non-zero (W2); P3
# REC-PLAN-DONE adds the ids when failed > 0 (W3); P4 the candidates merged on "bound" (W5); P5 the remote set ignored
# at save (W4); P6 the base written directly instead of ".next" (W7); P7 a number in the plan line (W8); P8 the daemon
# verbs read through recBaseFile, which is "" without the flag (W3); P9 rec-save resolves the DK through the store
# instead of reading the session's merge key (W9).
# NWP-20261225-04 (smut on rec_base_call, lsmut on rec_save_call): X1a the #rec restore widened to measure (K2); X1b
# the save widened to measure (L1); X2 the push run on rc 3 (L3); X3 the commit run after a failed push (L4); X4 the
# stage kept (L6); X5 the call site moved before `_push vault` (L7, static); X6 NOWHERE_REC_SET_RC not passed (K1).
# NWP-20261225-06, rec_base_contact (csmut): U1 the flag case removed (H1); U2 the stage kept (H2); U3 the agent skipped
# with no db (H3).
# NWP-20261228-06 (slice 4's texts wired, roamd half; §10 row 4): rec_base_sms under NOWHERE_CONVERGE=1 restores
# `<name>#rec` into $STATE/recset-sms first and hands rec-base NOWHERE_REC_SET and NOWHERE_REC_SET_RC on every path; S2
# and S4 under mode 1 expect ` set=0`, and G2 does too:
#   S8 mode 1 (restore 0 and 1): the restore runs before the SMS db is read, rec-base gets both variables and sees the
#      restored set, on the rows pipe and on the empty stdin of no db, no tool and a failed copy; the line ends
#      ` set=<rc>`; the #rec dir is gone
#   S9 measure: no restore, no NOWHERE_REC_* variable, and the line is today's, byte for byte
# rec_save_call is the save fold of every kind: run_lcase's LSET, LSMS, LSRC, LSOUT, LCRM and LSRM (lreset) set the
# restored files, the text db and the sms writer; the push stub records every file of out/ with its bytes:
#   L2 out/ holds the restored call.set when rec-save call starts; with no text db, `rec save sms: unread no-db db=none`
#   L3 rc 0 with no call.set runs on a profile with no #rec yet (a restored call.set is copied through)
#   L5 the unread call line names the shared push and commit: `set=0 unread <class> push=- commit=-`
#   L8 call 3, sms 0: out/ holds every restored kind (and no other file or dir) when the writers start; one push
#      carries the restored call.set and call.del and the new sms.set; one commit, after the push
#   L9 both 3: no push, no commit
#   L10 restore 1: nothing copied into out/, no push, no commit
#   L11 no call db (a DE text db): rec-save sms runs and pushes once, the call line says `unread no-db push=0 commit=0`
#   L12 a failed copy of the text db: `unread copy db=ce`, the call kind still pushes
#   L13 a writer that fails removes its files: the push carries the restored bytes (call 1, sms 0 and sms 1, call 0);
#      a failed copy, before or after the writers: no push, no commit, `rec save: unread copy-through`
#   L14 two saves in one session (LBETWEEN runs between them), the first push failing with one kind's writer at 0; the
#      second save skips that kind (no db) and pushes the other: the skipped writer runs on an empty stdin with no out/,
#      so the one commit advances the pushed kind's base only, never the base of the set the failed push held. Both
#      directions (call then sms, sms then call). L2 and L5 check that a skipped writer runs on an empty stdin too.
# Mutants: X7 no copy-through (L8, L2); X8 the push only on the call kind's 0 (L8, L11); X9 the copy despite a restore
# rc 1 (L10); X10 the sms kind skipped with no call db (L11); X11 rec_base_sms restores under measure (S9); X12
# NOWHERE_REC_SET dropped from rec_base_sms's no-db path (S8); X13 no repair after a writer removed its files (L13);
# X14 the skipped call writer not run, so a pending call base outlives a failed push (L14 call then sms, L5); X15 the
# same for the sms writer (L14 sms then call, L2).
# NWP-20261225-08 (slice 5, the calendar): rec_event.go's TestRecEvent* run here (Z1-Z8), and N1-N6 mutate rec_event.go
# through the same mut(): N1 the uid left out of the id (TestRecEventIdentity, Z1); N2 the attendees left out of the
# digest (TestRecEventEdits, Z2); N3 deleted events kept (TestRecEventLeftOut, Z3); N4 the end count not checked
# (TestRecEventStrict, Z4); N5 a failed parse keeps the old table (TestRecEventStrict, and again TestRecEventEmpty, Z7);
# N6 a title in the stdout line (TestRecEventNoNames, Z8). F7's old text is the kind check with event in it.
# rec_base_event is extracted BY NAME too and run the same way (the tool answers `calendar-rows`):
#   I1 off (unset, 0 or another word): nothing runs, no line, no stage
#   I2 on (measure, 1): the tool reads the staged copy (db and -wal), the agent gets kind `event` and the rows, the stage
#      is gone, roamd logs `rc=0`, name, pass and uid are unchanged; an agent exit 3 is logged and the helper returns 0
#   I3 no db, no tool, or a failed copy: `unread no-db`, `unread no-tool` or `unread copy`, the agent runs on an empty
#      stdin, no stage
#   I4 the call site (checked with R5/S6): once, after rec_base_sms in the same block, before its `fi`, in the
#      foreground. The R5/S6 check accepts, between rec_base_sms and that `fi`, only rec_base_contact and rec_base_event
#      lines, each once. The region cases run a stub rec_base_event, so G1-G4 are as they were.
#   O1 the flag case removed (I1); O2 the stage kept (I2); O3 the agent skipped with no db (I3), each through esmut.
# NWP-20261226-03 (slice 4, the texts' merge-in plans; pure functions, nothing calls them): rec_text_plan_test.go's
# TestRecTextPlan* run here (Sms, Flags, Deleted, Dup, Mms, Order, NoNames), and rec_del_test.go's TestRecDelTextKinds
# (the deletion record's sms and mms kinds). T1-T9 mutate rec_text_plan.go and rec_del.go through the same mut(): T1 a
# deleted remote inserted (Deleted); T2 seen not OR'd, T3 locked not OR'd (Flags); T4 a media MMS left out of Insert,
# T5 the inserted MMS's media count zeroed (Mms); T6 two live rows of one id both kept in Out (Dup); T7 recDelDecode
# refuses sms, T8 recDelDetect accepts an unknown kind (TextKinds; since NWP-20261227-02 recDelBaseKindOK's last
# `return false` made true); T9 the line prints a body (NoNames); T10 the call reader (recWireReadSet) takes call.del
# through the many-kind recDelDecode, so an sms or mms set reads as the call log's (CallKindBoundary, which also runs
# rec-save call on one). E5's text now keeps the recDelBaseKindOK(base) check and drops only liveOK and receiptOK.
# NWP-20261226-04 (slice 5, the per-record verdict, §8.2; pure functions, nothing calls them): rec_verdict_test.go's
# TestRecVerdict* run here, and Y1-Y8 mutate rec_verdict.go through the same mut(): Y1 both changed and different takes
# the local side, Y2 both changed but equal counted as a discard, Y6 no base, both different, takes the local side
# (TestRecVerdictTable); Y3 live absent read as a deletion, Y4 remote absent drops the live record
# (TestRecVerdictAbsence); Y5 a deleted live id kept in Out (TestRecVerdictDeleted); Y7 recEventVerdict accepts a kind
# other than event (TestRecVerdictEvent); Y8 an id in the line (TestRecVerdictNoNames).
# NWP-20261227-01 (slice 4, the `#rec` text record sets v1; pure functions, nothing calls them): rec_text_set_test.go's
# TestRecTextSet* run here (SmsRoundTrip, MmsRoundTrip, MediaHeld, Refusals, Order, BytesPinned), and A1-A7 mutate
# rec_text_set.go through the same mut(): A1 the kind byte not checked, A2 the id not re-derived, A7 trailing bytes
# accepted (Refusals); A3 the records not sorted (Order); A4 a media MMS encoded, A5 the media field not checked on
# decode (MediaHeld); A6 one SMS field dropped from the encoder's frame (BytesPinned).
# NWP-20261227-02 (slice 5, the `#rec` event record set v1 and the deletion record's contact and event kinds; pure
# functions, nothing calls them): rec_event_set_test.go's TestRecEventSet* run here (RoundTrip, Digests, Refusals,
# Order, BytesPinned), and rec_del_test.go's TestRecDelSlice5Kinds. J1-J7 mutate rec_event_set.go and rec_del.go
# through the same mut(): J1 the id not re-derived, J2 a deleted event accepted (Refusals); J3 the reminders dropped
# from the record (RoundTrip); J4 the records unsorted (Order); J5 the digests keyed by uid, not id (Digests); J6
# recDelDecode refuses event, J7 recDelDetect refuses a contact base (Slice5Kinds).
# NWP-20261228-04 (slice 4 wired for texts, the sign-in half): rec_text_wire.go, the sign-in's SMS and MMS plans (from
# recSmsRun), GET-REC-TEXT-PLAN and REC-TEXT-PLAN-DONE: rec_text_wire_test.go's TestRecTextWire* run here (SigninPlan,
# Verbs, NoNames), and W1-W4 and W9 mutate rec_text_wire.go through the same mut(): W1 the plan built under measure, W2
# the remote deletions left in the base (SigninPlan); W3 GET-REC-TEXT-PLAN serves the other kind's file, W4
# REC-TEXT-PLAN-DONE joins the ids with failed > 0 (Verbs); W9 a body in a sign-in line (NoNames).
# NWP-20261228-05 (slice 4, the texts' save half): rec_text_save.go, `rec-save ... sms` (both text kinds from one
# sms-rows stdin, each with its own deletion detection and record, into sms.set, sms.del, mms.set and mms.del), and
# rec_wire.go's commit that advances every kind's pending base: rec_text_save_test.go's TestRecTextSave* run here
# (Save, Commit, NoNames). W5-W8 mutate rec_text_save.go and rec_wire.go through the same mut(): W5 rec-save sms
# removes another kind's file, W6 deletion detection skipped for mms (TestRecTextSave); W7 the commit advances only the
# call (TestRecTextSaveCommit); W8 a body in a line (TestRecTextSaveNoNames). The old `rec save commit: ok` is now
# `rec save commit: ok n=<k>` (rec_wire_test.go pins n=1 for the call kind alone).
# NWP-20261228-08 (slice 5, the `#rec` contact record set v1; pure functions, nothing calls them):
# rec_contact_set_test.go's TestRecContactSet* run here (RUN_RE's `RecContact`: RoundTrip, LeftOut, Refusals, Order,
# Digests, BytesPinned), and Z1-Z7 mutate rec_contact_set.go through the same mut(): Z1 the kind byte not checked, Z2
# the id not re-derived, Z5 the d-row order not checked, Z7 trailing bytes accepted (Refusals); Z3 the records not
# sorted (Order); Z4 a deleted row encoded (LeftOut); Z6 one d field dropped from the frame (BytesPinned). These Z
# labels are mutants; the Z1-Z8 named under NWP-20261225-08 above are rec_event_test.go's cases.
# NWP-20261228-09 (slice 5, the mint gate): rec_mint_test.go's TestRecMintMarker and TestRecMintVerb run here, and
# W11-W14 mutate rec_mint.go and rec_contact.go through the same mut(): W11 a marker written under measure, W12 the
# contact marker kept after a failed read (TestRecMintMarker); W13 GET-REC-MINT answers without checking the caller,
# W14 the two kinds' words swapped (TestRecMintVerb).
# NWP-20261229-02 (slice 5 wired for contacts and events, the sign-in half): rec_record_wire.go, the sign-in's contact
# and event plans (from recContactRun and recEventRun), GET-REC-RECORD-PLAN and REC-RECORD-PLAN-DONE:
# rec_record_wire_test.go's TestRecRecordWire* run here (RUN_RE's `RecRecordWire`: SigninPlan, Verbs, NoNames), and
# Q1-Q6 mutate rec_record_wire.go through the same mut(): Q1 the plan built under measure, Q2 the base taken from the
# remote set, so a remote edit is not a replace, Q3 the remote deletions left in the base (SigninPlan); Q4
# REC-RECORD-PLAN-DONE adds without overwriting a held digest, Q5 it moves the base with failed > 0 (Verbs); Q6 a nid in
# a daemon line (NoNames). These Q labels are mutants; the Q1-Q8 named under NWP-20261225-06 above are
# rec_contact_test.go's cases.
# NWP-20261229-03 (slice 5, the records' save half): rec_record_save.go, `rec-save ... contact` (contacts-rows on stdin)
# and `rec-save ... event` (calendar-rows), each folding its kind into contact.set and contact.del, or event.set and
# event.del, by the per-record verdict with its deletion record, and rec_wire.go's commit, which now advances the
# contact and event bases too: rec_record_save_test.go's TestRecRecordSave* run here (Save, Commit, NoNames). Q7-Q12
# mutate rec_record_save.go and rec_wire.go through the same mut() (B161a, the sign-in half, takes Q1-Q6; these Q
# labels are mutants, the Q1-Q8 named under NWP-20261225-06 above are rec_contact_test.go's cases): Q7 the verdict
# called with the live table as base, Q8 an 'r' id published from the live row, Q9 the merged deletions not passed to
# the verdict, Q10 another kind's file removed from the out dir (TestRecRecordSave); Q11 the commit skips event
# (TestRecRecordSaveCommit); Q12 a record field in a line (TestRecRecordSaveNoNames). W7's anchor is the five-base
# commit call.
# NWP-20261229-04 (slice 5's records wired, roamd half; §10 row 5): rec_base_contact and rec_base_event under
# NOWHERE_CONVERGE=1 restore `<name>#rec` into $STATE/recset-contact and recset-event first and hand rec-base
# NOWHERE_REC_SET and NOWHERE_REC_SET_RC on every path; H2, H3, I2 and I3 under mode 1 expect ` set=0`:
#   H5 / I5 mode 1 (restore 0 and 1): the restore runs before the db is read, rec-base gets both variables and sees the
#      restored set, on the rows pipe and on the empty stdin of no db, no tool and a failed copy of the db or its -wal;
#      the line ends ` set=<rc>`; the #rec dir and the stage are gone
#   H6 / I6 measure: no restore, no NOWHERE_REC_* variable, and the line is today's, byte for byte
# rec_save_call runs a contact writer and an event writer after the sms writer (run_lcase's LCDB, LEDB, LCRC, LERC,
# LCOUT, LEOUT, LKRM and LERM):
#   L15 call 3, sms 3, contact 0: each writer reads its staged CE db and -wal and gets the restored set and out/; one
#      push carries every restored kind and the new contact.set; one commit, after the push
#   L16 event 0 alone pushes; event 2 alone (and contact 2 with event 2) pushes nothing and commits nothing
#   L17 no contacts db, no tool, a failed copy of either db: the skipped writer runs on an empty stdin with no out/,
#      and the other kind's writer still runs and pushes
#   L18 contact 1 removes its files, event 0: the push carries the restored contact bytes (repair after all writers)
#   L19 a failed push: no commit; then a save with no contacts db and event 0: the commit never advances the
#      unpublished contact base
# Mutants: X16 the push ignores the contact kind's 0 (L15); X17 an exit 2 read as written (L16); X18 the event writer
# skipped when contacts2.db is missing (L17); X19 rec_base_contact restores under measure (H6); X20 NOWHERE_REC_SET
# dropped from rec_base_event's no-db path (I5); X21 the repair loop moved before the record writers (L18). smut_in
# takes further <old line> <new line> pairs for X21.
# NWP-20270103-01 (the MMS part-bytes measurement a `#rec` text record v2 is sized on): rec_base_sms, once the db copy
# succeeded, stats the files in /data/user_de/<uid>/com.android.providers.telephony/app_parts (one find, at most 3 s)
# and hands both piped rec-base calls NOWHERE_MMS_PARTS; rec_sms.go's recMmsPartsMeasure and recMmsBytesBucket put
# media_msgs, part_files, part_bytes and part_max after table_bytes on the mms line (TestRecSmsRun, TestRecMmsBytesBucket,
# TestRecSmsNoNames), and signin_summary.go reads them (TestSigninSummaryRecMmsParts). run_scase's [parts] sets the dir:
#   S10 three files of 1, 20000 and 70000 bytes (measure, 1): the agent gets `3 90001 70000`, roamd's line is unchanged
#   S11 no app_parts dir: `none`; no db: the empty-stdin call gets no NOWHERE_MMS_PARTS at all
#   S12 a stub find that prints a size and exits 1: `unread`
#   S13 a stub find that prints a non-digit line: `unread`, and no file name reaches the log or the agent; a stub find
#       that prints a size and a false `nowhere-rc=1` line and exits 0: `unread` (one trailer, and it is the last line)
# Mutants (Z1-Z8 are rec_event_test.go's cases, so these are PB): PB1 the rc trailer ignored (S12); PB2 the digits
# check dropped (S13); PB3 NOWHERE_MMS_PARTS not passed on the mode-1 call (S10); PB4 a bucket bound made <=
# (TestRecMmsBytesBucket); PB5 media_msgs counts every mms row (TestRecSmsRun); PB6 the tail made required in the
# regexp (TestSigninSummaryRecMmsParts); PB7 the unparsed env value printed raw (TestRecSmsRun); PB8 a second rc trailer
# accepted (S13).
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
RUN_RE='RecBase|SigninSummary|RecSet|RecPlan|RecDel|RecSms|RecMms|RecWire|RecContact|RecEvent|RecTextPlan|RecVerdict|RecTextSet|RecEventSet|RecContactDigest|RecContactVerdict|RecTextWire|RecTextSave|RecMint|RecRecordWire|RecRecordSave'
# go's default of 10 minutes was passed under load (mutants M20 and O1, harvest 96). 30 minutes is still below the
# shortest step limit CI uses (3600 s), so a run that hangs is named by its own suite and not cut off by the runner.
GO_TIMEOUT=30m
ROAMD=../vendor-common/bin/nowhere_roamd.sh
MUTATE=0
[ "${1:-}" = --mutate ] && MUTATE=1

timed_out() { # timed_out <rc> <output>: true only for a failed run with go test's own timeout panic at a line start
  local rc="$1" out="$2" nl=$'\n'
  [ "$rc" -ne 0 ] && [[ "$nl$out" == *"$nl"'panic: test timed out after '* ]]
}

out=$(go test -count=1 -timeout "$GO_TIMEOUT" -run "$RUN_RE" -v . 2>&1); rc=$?
if timed_out "$rc" "$out"; then echo "TIMED-OUT the plain run -- go test ran past $GO_TIMEOUT: a loaded host, or a test that hangs"; fi
report_plain_run "$rc" "$out" || exit 1

# ---------------------------------------------------------------------------------------------------- roamd
SHELLS=()
seen=" "
for s in bash sh dash mksh; do
  p=$(command -v "$s" 2>/dev/null) || continue
  r=$(readlink -f "$p")
  case "$seen" in *" $r "*) continue ;; esac
  seen="$seen$r "; SHELLS+=("$p")
done
[ "${#SHELLS[@]}" -gt 0 ] || { echo "FAIL: no shell found"; exit 2; }
echo "shells: ${SHELLS[*]}"

FN=$(mktemp -p "$W" fn.XXXX) || exit 2
awk '$0 == "rec_base_call() { # <uid>" {f=1} f{print} f&&/^\}$/{exit}' "$ROAMD" > "$FN"
if [ ! -s "$FN" ] || ! grep -q 'calllog-rows' "$FN"; then echo "FAIL: could not extract rec_base_call from $ROAMD"; exit 2; fi
FNS=$(mktemp -p "$W" fns.XXXX) || exit 2
awk '$0 == "rec_base_sms() { # <uid>" {f=1} f{print} f&&/^\}$/{exit}' "$ROAMD" > "$FNS"
if [ ! -s "$FNS" ] || ! grep -q 'sms-rows' "$FNS"; then echo "FAIL: could not extract rec_base_sms from $ROAMD"; exit 2; fi
FNL=$(mktemp -p "$W" fnl.XXXX) || exit 2
awk '$0 == "rec_save_call() { # <uid>" {f=1} f{print} f&&/^\}$/{exit}' "$ROAMD" > "$FNL"
if [ ! -s "$FNL" ] || ! grep -q 'rec-save s3' "$FNL"; then echo "FAIL: could not extract rec_save_call from $ROAMD"; exit 2; fi
FNC=$(mktemp -p "$W" fnc.XXXX) || exit 2
awk '$0 == "rec_base_contact() { # <uid>" {f=1} f{print} f&&/^\}$/{exit}' "$ROAMD" > "$FNC"
if [ ! -s "$FNC" ] || ! grep -q 'contacts-rows' "$FNC"; then echo "FAIL: could not extract rec_base_contact from $ROAMD"; exit 2; fi
FNE=$(mktemp -p "$W" fne.XXXX) || exit 2   # NWP-20261225-08
awk '$0 == "rec_base_event() { # <uid>" {f=1} f{print} f&&/^\}$/{exit}' "$ROAMD" > "$FNE"
if [ ! -s "$FNE" ] || ! grep -q 'calendar-rows' "$FNE"; then echo "FAIL: could not extract rec_base_event from $ROAMD"; exit 2; fi

TOTAL=0
DBREL='data/user/10/com.android.providers.contacts/databases/calllog.db'
ROWS=$'3135353530313031\t1700000000000\t42\t1\t0\t1\nend 1'

# run_case <shell> <fn file> <mode> <db yes|no> <tool yes|no> [agent rc] [restore rc]: sets T, the case root. The
# helper's status goes to $T/rc; the stubs record to $T/calls; a stage seen by the tool is recorded as `staged db` /
# `staged wal`. NWP-20261225-04: the agent's `restore` (the `#rec` restore, mode 1) records its arguments, leaves a
# call.set in its destination and exits with [restore rc]; `rec-base` records NOWHERE_REC_SET and NOWHERE_REC_SET_RC.
T=
run_case() {
  local sh=$1 fn=$2 mode=$3 db=$4 tool=$5 arc=${6:-0} rrc=${7:-0}
  T=$(mktemp -d -p "$W" case.XXXX) || return 1
  mkdir -p "$T/bin" "$T/state" "$(dirname "$T/$DBREL")"
  if [ "$db" = yes ]; then printf 'db' > "$T/$DBREL"; printf 'wal' > "$T/$DBREL-wal"; fi
  if [ "$tool" = yes ]; then
    cat > "$T/bin/nowhere_db_fix" <<EOF
#!/bin/sh
echo "tool \$1" >> "$T/calls"
[ -f "\$2" ] && echo "staged db" >> "$T/calls"
[ -f "\$2-wal" ] && echo "staged wal" >> "$T/calls"
printf '%s\n' '$(printf '%s' "$ROWS" | sed -n 1p)' 'end 1'
EOF
    chmod +x "$T/bin/nowhere_db_fix"
  fi
  cat > "$T/agent" <<EOF
#!/bin/sh
echo "agent \$1 \$2 \$3 \$4 \$5" >> "$T/calls"
if [ "\$1" = restore ]; then mkdir -p "\$5" && echo set > "\$5/call.set"; exit $rrc; fi
echo "agent env set=\${NOWHERE_REC_SET-unset} rc=\${NOWHERE_REC_SET_RC-unset}" >> "$T/calls"
in=\$(cat)
if [ -z "\$in" ]; then echo "agent stdin empty" >> "$T/calls"; else echo "agent stdin \$in" | tr '\t\n' ' _' >> "$T/calls"; echo >> "$T/calls"; fi
echo "rec base call: stub"
exit $arc
EOF
  chmod +x "$T/agent"
  sed -e "s#/data/#$T/data/#g" -e "s#/system/bin/nowhere_db_fix#$T/bin/nowhere_db_fix#g" "$fn" > "$T/fn"
  {
    printf 'LOG="%s/log"; STATE="%s/state"; AGENT="%s/agent"; name="rbprof"; pass="rbpass"; _se_v=""; _fh_v=""\n' "$T" "$T" "$T"
    case "$mode" in unset) printf 'unset NOWHERE_CONVERGE\n' ;; *) printf 'NOWHERE_CONVERGE="%s"\n' "$mode" ;; esac
    printf 'pw() { printf "%%s\\n" "%s/pw.$1"; }\n' "$T"   # NWP-20261218-06: the name and the pass both go through pw
    printf 'pwv() { [ -z "$1" ] || pw "$1"; }\n'
    printf 'cp() { echo "cp" >> "%s/calls"; command cp "$@"; }\n' "$T"
    cat "$T/fn"
    printf 'rec_base_call 10; echo "$?" > "%s/rc"\n' "$T"
  } > "$T/run.sh"
  : > "$T/log"
  if [ "${sh##*/}" = bash ]; then "$sh" --posix "$T/run.sh" >/dev/null 2>&1
  else "$sh" "$T/run.sh" >/dev/null 2>&1; fi
  return 0
}

logged() { local c; c=$(cat "$T/log" 2>/dev/null); case "$c" in *"$1"*) return 0 ;; esac; return 1; }
calls() { local c; c=$(cat "$T/calls" 2>/dev/null); case "$c" in *"$1"*) return 0 ;; esac; return 1; }

# cases <shell> <fn file> <quiet>: R1-R4; prints each failed check (every check when not quiet); returns the number of
# failed checks. A check's name starts with its case (R1 ...), so a mutant run can say which case convicted it.
FAILED=
cases() {
  local sh=$1 fn=$2 quiet=$3 n=0 m x y
  FAILED=
  chk() {
    if [ "$1" = 0 ]; then [ -n "$quiet" ] || echo "  ok    [$sh] $2"
    else [ -n "$quiet" ] || echo "  FAIL  [$sh] $2"; n=$((n + 1)); FAILED="$FAILED|$2"; fi
  }
  t() { if "$@"; then echo 0; else echo 1; fi; }
  for m in unset 0 yes; do
    run_case "$sh" "$fn" "$m" yes yes || return 99
    chk "$(t [ ! -e "$T/calls" ])" "R1 off ($m): nothing runs"
    chk "$(t [ ! -s "$T/log" ])" "R1 off ($m): no line"
    chk "$(t [ ! -e "$T/state/recbase" ])" "R1 off ($m): no stage"
    chk "$(t [ "$(cat "$T/rc")" = 0 ])" "R1 off ($m): returns 0"
  done
  for m in measure 1; do
    run_case "$sh" "$fn" "$m" yes yes || return 99
    chk "$(t calls "tool calllog-rows")" "R2 on ($m): the tool reads the call log"
    chk "$(t calls "staged db")" "R2 on ($m): the tool reads the staged db"
    chk "$(t calls "staged wal")" "R2 on ($m): the -wal is staged beside it"
    chk "$(t calls "agent rec-base s3 $T/pw.rbprof $T/pw.rbpass call")" "R2 on ($m): the agent runs rec-base with the name file and the pass file"
    chk "$(t calls "agent stdin 3135353530313031 1700000000000 42 1 0 1_end 1")" "R2 on ($m): the agent reads the tool's rows"
    chk "$(t [ ! -e "$T/state/recbase" ])" "R2 on ($m): the stage is gone after the call"
    if [ "$m" = 1 ]; then x=" set=0"; else x=""; fi
    chk "$(t logged "[roamd] rec base call: rc=0$x (user 10)")" "R2 on ($m): roamd logs rc=0$x"
    chk "$(t [ "$(cat "$T/rc")" = 0 ])" "R2 on ($m): returns 0"
  done
  # NWP-20261225-04: K1 mode 1 restores `#rec` first and hands its exit code to rec-base; K2 measure is today's call.
  run_case "$sh" "$fn" 1 yes yes 0 7 || return 99
  chk "$(t calls "agent restore s3 $T/pw.rbprof#rec $T/pw.rbpass $T/state/recset")" "K1 mode 1: the agent restores #rec into the stage, name and pass by file"
  chk "$(t before "agent restore" "agent rec-base")" "K1 mode 1: the #rec restore runs before the rec-base pipe"
  chk "$(t before "agent restore" "tool calllog-rows")" "K1 mode 1: the #rec restore runs before the call log is read"
  chk "$(t calls "agent env set=$T/state/recset rc=7")" "K1 mode 1: rec-base gets NOWHERE_REC_SET and NOWHERE_REC_SET_RC=7"
  chk "$(t calls "agent stdin 3135353530313031 1700000000000 42 1 0 1_end 1")" "K1 mode 1: rec-base still reads the tool's rows"
  chk "$(t grep -qx '\[roamd\] rec base call: rc=0 set=7 (user 10)' "$T/log")" "K1 mode 1: the line ends set=7"
  chk "$(t [ ! -e "$T/state/recset" ])" "K1 mode 1: the #rec stage is gone"
  chk "$(t [ ! -e "$T/state/recbase" ])" "K1 mode 1: the call log stage is gone"
  run_case "$sh" "$fn" 1 no yes 0 7 || return 99
  chk "$(t calls "agent env set=$T/state/recset rc=7")" "K1 mode 1, no db: the empty-stdin rec-base gets NOWHERE_REC_SET_RC=7"
  chk "$(t grep -qx '\[roamd\] rec base call: unread no-db set=7 (user 10)' "$T/log")" "K1 mode 1, no db: the line ends set=7"
  chk "$(t [ ! -e "$T/state/recset" ])" "K1 mode 1, no db: the #rec stage is gone"
  for x in "yes yes" "no yes" "yes no"; do
    set -- $x
    run_case "$sh" "$fn" measure "$1" "$2" || return 99
    chk "$(t [ "$(grep -c 'agent restore' "$T/calls")" = 0 ])" "K2 measure (db $1, tool $2): no restore"
    chk "$(t calls "agent env set=unset rc=unset")" "K2 measure (db $1, tool $2): no NOWHERE_REC_* env"
    case "$1$2" in yesyes) y="rc=0" ;; noyes) y="unread no-db" ;; *) y="unread no-tool" ;; esac
    chk "$(t [ "$(grep '^\[roamd\]' "$T/log")" = "[roamd] rec base call: $y (user 10)" ])" "K2 measure (db $1, tool $2): the line is today's, byte for byte"
    chk "$(t [ ! -e "$T/state/recset" ])" "K2 measure (db $1, tool $2): no #rec stage"
  done
  run_case "$sh" "$fn" measure yes yes 3 || return 99
  chk "$(t logged "[roamd] rec base call: rc=3 (user 10)")" "R2 on, agent exit 3: roamd logs rc=3"
  chk "$(t [ "$(cat "$T/rc")" = 0 ])" "R2 on, agent exit 3: returns 0"
  chk "$(t [ ! -e "$T/state/recbase" ])" "R2 on, agent exit 3: the stage is gone after the call"
  run_case "$sh" "$fn" measure yes no || return 99
  chk "$(t logged "[roamd] rec base call: unread no-tool (user 10)")" "R3 no tool: unread no-tool"
  chk "$(t calls "agent stdin empty")" "R3 no tool: the agent runs on an empty stdin"
  chk "$(t [ ! -e "$T/state/recbase" ])" "R3 no tool: no stage"
  chk "$(t [ "$(cat "$T/rc")" = 0 ])" "R3 no tool: returns 0"
  run_case "$sh" "$fn" 1 no yes || return 99
  chk "$(t logged "[roamd] rec base call: unread no-db set=0 (user 10)")" "R4 no db: unread no-db"
  chk "$(t calls "agent stdin empty")" "R4 no db: the agent runs on an empty stdin"
  chk "$(t [ ! -e "$T/state/recbase" ])" "R4 no db: no stage"
  return "$n"
}

# NWP-20261224-04: rec_base_sms. run_scase <shell> <fn file> <mode> <db ce|de|both|no> <tool yes|no> [agent rc]
# [copy fails: no|db|wal] [restore rc]: sets T. The CE db holds `cedb` (its -wal `cewal`), the DE db `dedb` (`dewal`); the
# tool records what the staged copy holds and whether it is under the stage. The helper runs with uid=7 set, as the
# sign-in has it. NWP-20261228-06: the agent's `restore` (the `#rec` restore, mode 1) records its arguments, leaves an
# sms.set in its destination and exits [restore rc]; `rec-base` records NOWHERE_REC_SET and NOWHERE_REC_SET_RC and
# whether the restored sms.set is there when it runs.
SMSREL='com.android.providers.telephony/databases/mmssms.db'
PARTSREL='com.android.providers.telephony/app_parts'
run_scase() {
  local sh=$1 fn=$2 mode=$3 db=$4 tool=$5 arc=${6:-0} cpf=${7:-no} rrc=${8:-0} parts=${9:-nodir}
  T=$(mktemp -d -p "$W" scase.XXXX) || return 1
  mkdir -p "$T/bin" "$T/state" "$(dirname "$T/data/user/10/$SMSREL")" "$(dirname "$T/data/user_de/10/$SMSREL")"
  # NWP-20270103-01: [parts] is the app_parts dir: nodir, files (three files of 1, 20000 and 70000 bytes), or a dir
  # with a stub find first on PATH: fail (prints a size and exits 1), junk (prints a non-digit line and exits 0),
  # trailer (prints a size and a false `nowhere-rc=1` line and exits 0)
  case "$parts" in
    nodir) ;;
    *) mkdir -p "$T/data/user_de/10/$PARTSREL" "$T/fbin"
       head -c 1 /dev/zero > "$T/data/user_de/10/$PARTSREL/PART_1"
       head -c 20000 /dev/zero > "$T/data/user_de/10/$PARTSREL/PART_2"
       head -c 70000 /dev/zero > "$T/data/user_de/10/$PARTSREL/PART_3" ;;
  esac
  case "$parts" in
    fail) printf '#!/bin/sh\necho 5\nexit 1\n' > "$T/fbin/find"; chmod +x "$T/fbin/find" ;;
    junk) printf '#!/bin/sh\necho 5\necho PART_1\nexit 0\n' > "$T/fbin/find"; chmod +x "$T/fbin/find" ;;
    trailer) printf '#!/bin/sh\necho 5\necho nowhere-rc=1\nexit 0\n' > "$T/fbin/find"; chmod +x "$T/fbin/find" ;;
  esac
  case "$db" in ce|both) printf 'cedb' > "$T/data/user/10/$SMSREL"; printf 'cewal' > "$T/data/user/10/$SMSREL-wal" ;; esac
  case "$db" in de|both) printf 'dedb' > "$T/data/user_de/10/$SMSREL"; printf 'dewal' > "$T/data/user_de/10/$SMSREL-wal" ;; esac
  if [ "$tool" = yes ]; then
    cat > "$T/bin/nowhere_db_fix" <<EOF
#!/bin/sh
echo "tool \$1" >> "$T/calls"
case "\$2" in "$T/state/recbase-sms/"*) echo "staged in the stage" >> "$T/calls" ;; esac
[ -f "\$2" ] && echo "staged db \$(cat "\$2")" >> "$T/calls"
[ -f "\$2-wal" ] && echo "staged wal \$(cat "\$2-wal")" >> "$T/calls"
printf '%s\n' 'sms-row-fixture' 'end 1'
EOF
    chmod +x "$T/bin/nowhere_db_fix"
  fi
  cat > "$T/agent" <<EOF
#!/bin/sh
echo "agent \$1 \$2 \$3 \$4 \$5" >> "$T/calls"
if [ "\$1" = restore ]; then mkdir -p "\$5" && echo set > "\$5/sms.set"; exit $rrc; fi
echo "agent env set=\${NOWHERE_REC_SET-unset} rc=\${NOWHERE_REC_SET_RC-unset}" >> "$T/calls"
echo "agent parts=\${NOWHERE_MMS_PARTS-unset}." >> "$T/calls"
[ -f "\${NOWHERE_REC_SET:-/nonexistent}/sms.set" ] && echo "agent sees the restored sms.set" >> "$T/calls"
in=\$(cat)
if [ -z "\$in" ]; then echo "agent stdin empty" >> "$T/calls"; else echo "agent stdin \$in" | tr '\t\n' ' _' >> "$T/calls"; echo >> "$T/calls"; fi
echo "rec base sms: stub"
exit $arc
EOF
  chmod +x "$T/agent"
  sed -e "s#/data/#$T/data/#g" -e "s#/system/bin/nowhere_db_fix#$T/bin/nowhere_db_fix#g" "$fn" > "$T/fn"
  {
    printf 'LOG="%s/log"; STATE="%s/state"; AGENT="%s/agent"; name="rbprof"; pass="rbpass"; uid=7; _se_v=""; _fh_v=""\n' "$T" "$T" "$T"
    case "$mode" in unset) printf 'unset NOWHERE_CONVERGE\n' ;; *) printf 'NOWHERE_CONVERGE="%s"\n' "$mode" ;; esac
    printf 'pw() { printf "%%s\\n" "%s/pw.$1"; }\n' "$T"
    printf 'pwv() { [ -z "$1" ] || pw "$1"; }\n'
    printf 'cp() { echo "cp" >> "%s/calls"; case "%s:$1" in db:*mmssms.db|wal:*-wal) return 1 ;; esac; command cp "$@"; }\n' "$T" "$cpf"
    [ ! -d "$T/fbin" ] || printf 'PATH="%s/fbin:$PATH"\n' "$T"
    cat "$T/fn"
    printf 'rec_base_sms 10; echo "$?" > "%s/rc"; echo "$name|$pass|$uid" > "%s/globals"\n' "$T" "$T"
  } > "$T/run.sh"
  : > "$T/log"
  if [ "${sh##*/}" = bash ]; then "$sh" --posix "$T/run.sh" >/dev/null 2>&1 </dev/null
  else "$sh" "$T/run.sh" >/dev/null 2>&1 </dev/null; fi
  return 0
}

# scases <shell> <fn file> <quiet>: S1-S5 and S7, as cases does for R1-R4.
scases() {
  local sh=$1 fn=$2 quiet=$3 n=0 m c x r
  FAILED=
  chk() {
    if [ "$1" = 0 ]; then [ -n "$quiet" ] || echo "  ok    [$sh] $2"
    else [ -n "$quiet" ] || echo "  FAIL  [$sh] $2"; n=$((n + 1)); FAILED="$FAILED|$2"; fi
  }
  t() { if "$@"; then echo 0; else echo 1; fi; }
  for m in unset 0 yes; do
    run_scase "$sh" "$fn" "$m" ce yes || return 99
    chk "$(t [ ! -e "$T/calls" ])" "S1 off ($m): nothing runs"
    chk "$(t [ ! -s "$T/log" ])" "S1 off ($m): no line"
    chk "$(t [ ! -e "$T/state/recbase-sms" ])" "S1 off ($m): no stage"
    chk "$(t [ "$(cat "$T/rc")" = 0 ])" "S1 off ($m): returns 0"
  done
  for m in measure 1; do
    run_scase "$sh" "$fn" "$m" ce yes || return 99
    chk "$(t calls "tool sms-rows")" "S2 on ($m): the tool reads the SMS rows"
    chk "$(t calls "staged in the stage")" "S2 on ($m): the tool reads a copy in the stage"
    chk "$(t calls "staged db cedb")" "S2 on ($m): the copy is the CE db"
    chk "$(t calls "staged wal cewal")" "S2 on ($m): the CE -wal is staged beside it"
    chk "$(t calls "agent rec-base s3 $T/pw.rbprof $T/pw.rbpass sms")" "S2 on ($m): the agent runs rec-base sms with the name file and the pass file"
    chk "$(t calls "agent stdin sms-row-fixture_end 1")" "S2 on ($m): the agent reads the tool's rows"
    chk "$(t [ ! -e "$T/state/recbase-sms" ])" "S2 on ($m): the stage is gone after the call"
    if [ "$m" = 1 ]; then x=" set=0"; else x=""; fi
    chk "$(t logged "[roamd] rec base sms: rc=0 db=ce$x (user 10)")" "S2 on ($m): roamd logs rc=0 db=ce$x"
    chk "$(t [ "$(cat "$T/rc")" = 0 ])" "S2 on ($m): returns 0"
    chk "$(t [ "$(cat "$T/globals")" = "rbprof|rbpass|7" ])" "S2 on ($m): name, pass and uid are unchanged"
  done
  run_scase "$sh" "$fn" measure ce yes 3 || return 99
  chk "$(t logged "[roamd] rec base sms: rc=3 db=ce (user 10)")" "S2 on, agent exit 3: roamd logs rc=3"
  chk "$(t [ "$(cat "$T/rc")" = 0 ])" "S2 on, agent exit 3: returns 0"
  chk "$(t [ ! -e "$T/state/recbase-sms" ])" "S2 on, agent exit 3: the stage is gone after the call"
  run_scase "$sh" "$fn" 1 both yes || return 99
  chk "$(t calls "staged db cedb")" "S2 on, CE and DE: the CE db is read"
  chk "$(t logged "[roamd] rec base sms: rc=0 db=ce set=0 (user 10)")" "S2 on, CE and DE: roamd logs db=ce"
  run_scase "$sh" "$fn" measure de yes || return 99
  chk "$(t calls "staged db dedb")" "S3 DE only: the DE db is read"
  chk "$(t calls "staged wal dewal")" "S3 DE only: the DE -wal is staged beside it"
  chk "$(t calls "agent stdin sms-row-fixture_end 1")" "S3 DE only: the agent reads the tool's rows"
  chk "$(t logged "[roamd] rec base sms: rc=0 db=de (user 10)")" "S3 DE only: roamd logs db=de"
  chk "$(t [ ! -e "$T/state/recbase-sms" ])" "S3 DE only: the stage is gone after the call"
  run_scase "$sh" "$fn" 1 no yes || return 99
  chk "$(t logged "[roamd] rec base sms: unread no-db db=none set=0 (user 10)")" "S4 no db: unread no-db db=none"
  chk "$(t calls "agent rec-base s3 $T/pw.rbprof $T/pw.rbpass sms")" "S4 no db: the agent runs rec-base sms"
  chk "$(t calls "agent stdin empty")" "S4 no db: the agent runs on an empty stdin"
  chk "$(t [ ! -e "$T/state/recbase-sms" ])" "S4 no db: no stage"
  chk "$(t [ "$(cat "$T/rc")" = 0 ])" "S4 no db: returns 0"
  run_scase "$sh" "$fn" measure ce no || return 99
  chk "$(t logged "[roamd] rec base sms: unread no-tool db=ce (user 10)")" "S5 no tool: unread no-tool"
  chk "$(t calls "agent stdin empty")" "S5 no tool: the agent runs on an empty stdin"
  chk "$(t [ ! -e "$T/state/recbase-sms" ])" "S5 no tool: no stage"
  chk "$(t [ "$(cat "$T/rc")" = 0 ])" "S5 no tool: returns 0"
  for c in db wal; do
    run_scase "$sh" "$fn" measure ce yes 0 "$c" || return 99
    chk "$(t logged "[roamd] rec base sms: unread copy db=ce (user 10)")" "S7 copy of the $c fails: unread copy"
    chk "$(t [ "$(grep -c 'tool ' "$T/calls")" = 0 ])" "S7 copy of the $c fails: the tool does not run"
    chk "$(t calls "agent stdin empty")" "S7 copy of the $c fails: the agent runs on an empty stdin"
    chk "$(t [ ! -e "$T/state/recbase-sms" ])" "S7 copy of the $c fails: no stage"
  done
  # NWP-20261228-06: S8 mode 1 restores `#rec` into $STATE/recset-sms first and hands rec-base NOWHERE_REC_SET and
  # NOWHERE_REC_SET_RC on every path; the dir is gone after. S9 measure: no restore, no variable, today's line.
  for r in 0 1; do
    run_scase "$sh" "$fn" 1 ce yes 0 no "$r" || return 99
    chk "$(t calls "agent restore s3 $T/pw.rbprof#rec $T/pw.rbpass $T/state/recset-sms")" "S8 mode 1 (restore $r): the agent restores #rec into recset-sms, name and pass by file"
    chk "$(t before "agent restore" "tool sms-rows")" "S8 mode 1 (restore $r): the #rec restore runs before the SMS db is read"
    chk "$(t calls "agent env set=$T/state/recset-sms rc=$r")" "S8 mode 1 (restore $r): rec-base gets NOWHERE_REC_SET and NOWHERE_REC_SET_RC=$r"
    chk "$(t calls "agent sees the restored sms.set")" "S8 mode 1 (restore $r): the restored set is there when rec-base runs"
    chk "$(t calls "agent stdin sms-row-fixture_end 1")" "S8 mode 1 (restore $r): rec-base still reads the tool's rows"
    chk "$(t grep -qx "\[roamd\] rec base sms: rc=0 db=ce set=$r (user 10)" "$T/log")" "S8 mode 1 (restore $r): the line ends set=$r"
    chk "$(t [ ! -e "$T/state/recset-sms" ])" "S8 mode 1 (restore $r): the #rec dir is gone"
    chk "$(t [ ! -e "$T/state/recbase-sms" ])" "S8 mode 1 (restore $r): the stage is gone"
    run_scase "$sh" "$fn" 1 no yes 0 no "$r" || return 99
    chk "$(t calls "agent env set=$T/state/recset-sms rc=$r")" "S8 mode 1, no db (restore $r): rec-base gets NOWHERE_REC_SET and NOWHERE_REC_SET_RC=$r"
    chk "$(t calls "agent stdin empty")" "S8 mode 1, no db (restore $r): rec-base runs on an empty stdin"
    chk "$(t grep -qx "\[roamd\] rec base sms: unread no-db db=none set=$r (user 10)" "$T/log")" "S8 mode 1, no db (restore $r): the line ends set=$r"
    chk "$(t [ ! -e "$T/state/recset-sms" ])" "S8 mode 1, no db (restore $r): the #rec dir is gone"
  done
  run_scase "$sh" "$fn" 1 ce no 0 no 1 || return 99
  chk "$(t calls "agent env set=$T/state/recset-sms rc=1")" "S8 mode 1, no tool: rec-base gets NOWHERE_REC_SET and NOWHERE_REC_SET_RC=1"
  chk "$(t grep -qx '\[roamd\] rec base sms: unread no-tool db=ce set=1 (user 10)' "$T/log")" "S8 mode 1, no tool: the line ends set=1"
  chk "$(t [ ! -e "$T/state/recset-sms" ])" "S8 mode 1, no tool: the #rec dir is gone"
  run_scase "$sh" "$fn" 1 ce yes 0 db 0 || return 99
  chk "$(t calls "agent env set=$T/state/recset-sms rc=0")" "S8 mode 1, copy fails: rec-base gets NOWHERE_REC_SET and NOWHERE_REC_SET_RC=0"
  chk "$(t calls "agent stdin empty")" "S8 mode 1, copy fails: rec-base runs on an empty stdin"
  chk "$(t grep -qx '\[roamd\] rec base sms: unread copy db=ce set=0 (user 10)' "$T/log")" "S8 mode 1, copy fails: the line ends set=0"
  chk "$(t [ ! -e "$T/state/recset-sms" ])" "S8 mode 1, copy fails: the #rec dir is gone"
  for x in "ce yes" "no yes" "ce no"; do
    set -- $x
    run_scase "$sh" "$fn" measure "$1" "$2" || return 99
    chk "$(t [ "$(grep -c 'agent restore' "$T/calls" 2>/dev/null)" = 0 ])" "S9 measure (db $1, tool $2): no restore"
    chk "$(t calls "agent env set=unset rc=unset")" "S9 measure (db $1, tool $2): no NOWHERE_REC_* env"
    case "$1$2" in ceyes) r="rc=0 db=ce" ;; noyes) r="unread no-db db=none" ;; *) r="unread no-tool db=ce" ;; esac
    chk "$(t [ "$(grep '^\[roamd\]' "$T/log")" = "[roamd] rec base sms: $r (user 10)" ])" "S9 measure (db $1, tool $2): the line is today's, byte for byte"
    chk "$(t [ ! -e "$T/state/recset-sms" ])" "S9 measure (db $1, tool $2): no #rec dir"
  done
  # NWP-20270103-01: S10-S13, the part-bytes measurement roamd hands both piped rec-base calls as NOWHERE_MMS_PARTS.
  for m in measure 1; do
    if [ "$m" = 1 ]; then x=" set=0"; else x=""; fi
    run_scase "$sh" "$fn" "$m" ce yes 0 no 0 files || return 99
    chk "$(t calls "agent parts=3 90001 70000.")" "S10 app_parts ($m): the agent gets 3 90001 70000"
    chk "$(t calls "agent stdin sms-row-fixture_end 1")" "S10 app_parts ($m): the agent still reads the tool's rows"
    chk "$(t [ "$(grep '^\[roamd\]' "$T/log")" = "[roamd] rec base sms: rc=0 db=ce$x (user 10)" ])" "S10 app_parts ($m): roamd's line is unchanged"
    chk "$(t [ "$(cat "$T/rc")" = 0 ])" "S10 app_parts ($m): returns 0"
    run_scase "$sh" "$fn" "$m" ce yes || return 99
    chk "$(t calls "agent parts=none.")" "S11 no app_parts dir ($m): the agent gets none"
    run_scase "$sh" "$fn" "$m" no yes 0 no 0 files || return 99
    chk "$(t calls "agent parts=unset.")" "S11 no db ($m): the empty-stdin call gets no NOWHERE_MMS_PARTS"
    run_scase "$sh" "$fn" "$m" ce yes 0 no 0 fail || return 99
    chk "$(t calls "agent parts=unread.")" "S12 find exits 1 ($m): the agent gets unread"
    chk "$(t calls "agent stdin sms-row-fixture_end 1")" "S12 find exits 1 ($m): the agent still reads the tool's rows"
    chk "$(t [ "$(grep '^\[roamd\]' "$T/log")" = "[roamd] rec base sms: rc=0 db=ce$x (user 10)" ])" "S12 find exits 1 ($m): roamd's line is unchanged"
    run_scase "$sh" "$fn" "$m" ce yes 0 no 0 junk || return 99
    chk "$(t calls "agent parts=unread.")" "S13 find prints a non-digit line ($m): the agent gets unread"
    chk "$(t [ "$(grep -c PART_ "$T/log" "$T/calls" | awk -F: '{s += $NF} END {print s + 0}')" = 0 ])" "S13 find prints a non-digit line ($m): no file name reaches the log or the agent"
    run_scase "$sh" "$fn" "$m" ce yes 0 no 0 trailer || return 99
    chk "$(t calls "agent parts=unread.")" "S13 find prints its own rc trailer ($m): the agent gets unread"
  done
  return "$n"
}

# NWP-20261225-06: rec_base_contact. run_ccase <shell> <fn file> <mode> <db yes|no> <tool yes|no> [agent rc]
# [copy fails: no|db|wal]: sets T. The db holds `ctdb` (its -wal `ctwal`); the tool records what the staged copy holds
# and whether it is under the stage. The helper runs with uid=7 set, as the sign-in has it.
CTREL='com.android.providers.contacts/databases/contacts2.db'
run_ccase() {
  local sh=$1 fn=$2 mode=$3 db=$4 tool=$5 arc=${6:-0} cpf=${7:-no} rrc=${8:-0}
  T=$(mktemp -d -p "$W" ccase.XXXX) || return 1
  mkdir -p "$T/bin" "$T/state" "$(dirname "$T/data/user/10/$CTREL")"
  if [ "$db" = yes ]; then printf 'ctdb' > "$T/data/user/10/$CTREL"; printf 'ctwal' > "$T/data/user/10/$CTREL-wal"; fi
  if [ "$tool" = yes ]; then
    cat > "$T/bin/nowhere_db_fix" <<EOF
#!/bin/sh
echo "tool \$1" >> "$T/calls"
case "\$2" in "$T/state/recbase-contact/"*) echo "staged in the stage" >> "$T/calls" ;; esac
[ -f "\$2" ] && echo "staged db \$(cat "\$2")" >> "$T/calls"
[ -f "\$2-wal" ] && echo "staged wal \$(cat "\$2-wal")" >> "$T/calls"
printf '%s\n' 'contact-row-fixture' 'end 1 0'
EOF
    chmod +x "$T/bin/nowhere_db_fix"
  fi
  cat > "$T/agent" <<EOF
#!/bin/sh
echo "agent \$1 \$2 \$3 \$4 \$5" >> "$T/calls"
if [ "\$1" = restore ]; then mkdir -p "\$5" && echo set > "\$5/contact.set"; exit $rrc; fi
echo "agent env set=\${NOWHERE_REC_SET-unset} rc=\${NOWHERE_REC_SET_RC-unset}" >> "$T/calls"
[ -f "\${NOWHERE_REC_SET:-/nonexistent}/contact.set" ] && echo "agent sees the restored contact.set" >> "$T/calls"
in=\$(cat)
if [ -z "\$in" ]; then echo "agent stdin empty" >> "$T/calls"; else echo "agent stdin \$in" | tr '\t\n' ' _' >> "$T/calls"; echo >> "$T/calls"; fi
echo "rec base contact: stub"
exit $arc
EOF
  chmod +x "$T/agent"
  sed -e "s#/data/#$T/data/#g" -e "s#/system/bin/nowhere_db_fix#$T/bin/nowhere_db_fix#g" "$fn" > "$T/fn"
  {
    printf 'LOG="%s/log"; STATE="%s/state"; AGENT="%s/agent"; name="rbprof"; pass="rbpass"; uid=7; _se_v=""; _fh_v=""\n' "$T" "$T" "$T"
    case "$mode" in unset) printf 'unset NOWHERE_CONVERGE\n' ;; *) printf 'NOWHERE_CONVERGE="%s"\n' "$mode" ;; esac
    printf 'pw() { printf "%%s\\n" "%s/pw.$1"; }\n' "$T"
    printf 'pwv() { [ -z "$1" ] || pw "$1"; }\n'
    printf 'cp() { echo "cp" >> "%s/calls"; case "%s:$1" in db:*contacts2.db|wal:*-wal) return 1 ;; esac; command cp "$@"; }\n' "$T" "$cpf"
    cat "$T/fn"
    printf 'rec_base_contact 10; echo "$?" > "%s/rc"; echo "$name|$pass|$uid" > "%s/globals"\n' "$T" "$T"
  } > "$T/run.sh"
  : > "$T/log"
  if [ "${sh##*/}" = bash ]; then "$sh" --posix "$T/run.sh" >/dev/null 2>&1 </dev/null
  else "$sh" "$T/run.sh" >/dev/null 2>&1 </dev/null; fi
  return 0
}

# ccases <shell> <fn file> <quiet>: H1-H3, as cases does for R1-R4.
ccases() {
  local sh=$1 fn=$2 quiet=$3 n=0 m c x r
  FAILED=
  chk() {
    if [ "$1" = 0 ]; then [ -n "$quiet" ] || echo "  ok    [$sh] $2"
    else [ -n "$quiet" ] || echo "  FAIL  [$sh] $2"; n=$((n + 1)); FAILED="$FAILED|$2"; fi
  }
  t() { if "$@"; then echo 0; else echo 1; fi; }
  for m in unset 0 yes; do
    run_ccase "$sh" "$fn" "$m" yes yes || return 99
    chk "$(t [ ! -e "$T/calls" ])" "H1 off ($m): nothing runs"
    chk "$(t [ ! -s "$T/log" ])" "H1 off ($m): no line"
    chk "$(t [ ! -e "$T/state/recbase-contact" ])" "H1 off ($m): no stage"
    chk "$(t [ "$(cat "$T/rc")" = 0 ])" "H1 off ($m): returns 0"
  done
  for m in measure 1; do
    run_ccase "$sh" "$fn" "$m" yes yes || return 99
    chk "$(t calls "tool contacts-rows")" "H2 on ($m): the tool reads the contact rows"
    chk "$(t calls "staged in the stage")" "H2 on ($m): the tool reads a copy in the stage"
    chk "$(t calls "staged db ctdb")" "H2 on ($m): the copy is the CE contacts2.db"
    chk "$(t calls "staged wal ctwal")" "H2 on ($m): the -wal is staged beside it"
    chk "$(t calls "agent rec-base s3 $T/pw.rbprof $T/pw.rbpass contact")" "H2 on ($m): the agent runs rec-base contact with the name file and the pass file"
    chk "$(t calls "agent stdin contact-row-fixture_end 1 0")" "H2 on ($m): the agent reads the tool's rows"
    chk "$(t [ ! -e "$T/state/recbase-contact" ])" "H2 on ($m): the stage is gone after the call"
    if [ "$m" = 1 ]; then x=" set=0"; else x=""; fi
    chk "$(t logged "[roamd] rec base contact: rc=0$x (user 10)")" "H2 on ($m): roamd logs rc=0$x"
    chk "$(t [ "$(cat "$T/rc")" = 0 ])" "H2 on ($m): returns 0"
    chk "$(t [ "$(cat "$T/globals")" = "rbprof|rbpass|7" ])" "H2 on ($m): name, pass and uid are unchanged"
  done
  run_ccase "$sh" "$fn" measure yes yes 3 || return 99
  chk "$(t logged "[roamd] rec base contact: rc=3 (user 10)")" "H2 on, agent exit 3: roamd logs rc=3"
  chk "$(t [ "$(cat "$T/rc")" = 0 ])" "H2 on, agent exit 3: returns 0"
  chk "$(t [ ! -e "$T/state/recbase-contact" ])" "H2 on, agent exit 3: the stage is gone after the call"
  run_ccase "$sh" "$fn" 1 no yes || return 99
  chk "$(t logged "[roamd] rec base contact: unread no-db set=0 (user 10)")" "H3 no db: unread no-db"
  chk "$(t calls "agent rec-base s3 $T/pw.rbprof $T/pw.rbpass contact")" "H3 no db: the agent runs rec-base contact"
  chk "$(t calls "agent stdin empty")" "H3 no db: the agent runs on an empty stdin"
  chk "$(t [ ! -e "$T/state/recbase-contact" ])" "H3 no db: no stage"
  chk "$(t [ "$(cat "$T/rc")" = 0 ])" "H3 no db: returns 0"
  run_ccase "$sh" "$fn" measure yes no || return 99
  chk "$(t logged "[roamd] rec base contact: unread no-tool (user 10)")" "H3 no tool: unread no-tool"
  chk "$(t calls "agent stdin empty")" "H3 no tool: the agent runs on an empty stdin"
  chk "$(t [ ! -e "$T/state/recbase-contact" ])" "H3 no tool: no stage"
  chk "$(t [ "$(cat "$T/rc")" = 0 ])" "H3 no tool: returns 0"
  for c in db wal; do
    run_ccase "$sh" "$fn" measure yes yes 0 "$c" || return 99
    chk "$(t logged "[roamd] rec base contact: unread copy (user 10)")" "H3 copy of the $c fails: unread copy"
    chk "$(t [ "$(grep -c 'tool ' "$T/calls")" = 0 ])" "H3 copy of the $c fails: the tool does not run"
    chk "$(t calls "agent stdin empty")" "H3 copy of the $c fails: the agent runs on an empty stdin"
    chk "$(t [ ! -e "$T/state/recbase-contact" ])" "H3 copy of the $c fails: no stage"
  done
  # NWP-20261229-04: H5 mode 1 restores `#rec` into $STATE/recset-contact first and hands rec-base NOWHERE_REC_SET and
  # NOWHERE_REC_SET_RC on every path; the dir is gone after. H6 measure: no restore, no variable, today's line.
  for r in 0 1; do
    run_ccase "$sh" "$fn" 1 yes yes 0 no "$r" || return 99
    chk "$(t calls "agent restore s3 $T/pw.rbprof#rec $T/pw.rbpass $T/state/recset-contact")" "H5 mode 1 (restore $r): the agent restores #rec into recset-contact, name and pass by file"
    chk "$(t before "agent restore" "tool contacts-rows")" "H5 mode 1 (restore $r): the #rec restore runs before the db is read"
    chk "$(t calls "agent env set=$T/state/recset-contact rc=$r")" "H5 mode 1 (restore $r): rec-base gets NOWHERE_REC_SET and NOWHERE_REC_SET_RC=$r"
    chk "$(t calls "agent sees the restored contact.set")" "H5 mode 1 (restore $r): the restored set is there when rec-base runs"
    chk "$(t calls "agent stdin contact-row-fixture_end 1 0")" "H5 mode 1 (restore $r): rec-base still reads the tool's rows"
    chk "$(t grep -qx "\[roamd\] rec base contact: rc=0 set=$r (user 10)" "$T/log")" "H5 mode 1 (restore $r): the line ends set=$r"
    chk "$(t [ ! -e "$T/state/recset-contact" ])" "H5 mode 1 (restore $r): the #rec dir is gone"
    chk "$(t [ ! -e "$T/state/recbase-contact" ])" "H5 mode 1 (restore $r): the stage is gone"
    run_ccase "$sh" "$fn" 1 no yes 0 no "$r" || return 99
    chk "$(t calls "agent env set=$T/state/recset-contact rc=$r")" "H5 mode 1, no db (restore $r): rec-base gets NOWHERE_REC_SET"
    chk "$(t calls "agent sees the restored contact.set")" "H5 mode 1, no db (restore $r): the restored set is there when rec-base runs"
    chk "$(t calls "agent stdin empty")" "H5 mode 1, no db (restore $r): rec-base runs on an empty stdin"
    chk "$(t grep -qx "\[roamd\] rec base contact: unread no-db set=$r (user 10)" "$T/log")" "H5 mode 1, no db (restore $r): the line ends set=$r"
    chk "$(t [ ! -e "$T/state/recset-contact" ])" "H5 mode 1, no db (restore $r): the #rec dir is gone"
  done
  run_ccase "$sh" "$fn" 1 yes no 0 no 1 || return 99
  chk "$(t calls "agent env set=$T/state/recset-contact rc=1")" "H5 mode 1, no tool: rec-base gets NOWHERE_REC_SET and NOWHERE_REC_SET_RC=1"
  chk "$(t calls "agent stdin empty")" "H5 mode 1, no tool: rec-base runs on an empty stdin"
  chk "$(t grep -qx '\[roamd\] rec base contact: unread no-tool set=1 (user 10)' "$T/log")" "H5 mode 1, no tool: the line ends set=1"
  chk "$(t [ ! -e "$T/state/recset-contact" ])" "H5 mode 1, no tool: the #rec dir is gone"
  for c in db wal; do
    run_ccase "$sh" "$fn" 1 yes yes 0 "$c" 0 || return 99
    chk "$(t calls "agent env set=$T/state/recset-contact rc=0")" "H5 mode 1, copy of the $c fails: rec-base gets NOWHERE_REC_SET and NOWHERE_REC_SET_RC=0"
    chk "$(t calls "agent stdin empty")" "H5 mode 1, copy of the $c fails: rec-base runs on an empty stdin"
    chk "$(t grep -qx '\[roamd\] rec base contact: unread copy set=0 (user 10)' "$T/log")" "H5 mode 1, copy of the $c fails: the line ends set=0"
    chk "$(t [ ! -e "$T/state/recset-contact" ])" "H5 mode 1, copy of the $c fails: the #rec dir is gone"
    chk "$(t [ ! -e "$T/state/recbase-contact" ])" "H5 mode 1, copy of the $c fails: the stage is gone"
  done
  for x in "yes yes" "no yes" "yes no"; do
    set -- $x
    run_ccase "$sh" "$fn" measure "$1" "$2" || return 99
    chk "$(t [ "$(grep -c 'agent restore' "$T/calls" 2>/dev/null)" = 0 ])" "H6 measure (db $1, tool $2): no restore"
    chk "$(t calls "agent env set=unset rc=unset")" "H6 measure (db $1, tool $2): no NOWHERE_REC_* env"
    case "$1$2" in yesyes) r="rc=0" ;; noyes) r="unread no-db" ;; *) r="unread no-tool" ;; esac
    chk "$(t [ "$(grep '^\[roamd\]' "$T/log")" = "[roamd] rec base contact: $r (user 10)" ])" "H6 measure (db $1, tool $2): the line is today's, byte for byte"
    chk "$(t [ ! -e "$T/state/recset-contact" ])" "H6 measure (db $1, tool $2): no #rec dir"
  done
  return "$n"
}

# NWP-20261225-08: rec_base_event. run_ecase <shell> <fn file> <mode> <db yes|no> <tool yes|no> [agent rc]
# [copy fails: no|db|wal]: sets T. The CE db holds `caldb` (its -wal `calwal`); the tool records what the staged copy
# holds and whether it is under the stage. The helper runs with uid=7 set, as the sign-in has it.
CALREL='com.android.providers.calendar/databases/calendar.db'
run_ecase() {
  local sh=$1 fn=$2 mode=$3 db=$4 tool=$5 arc=${6:-0} cpf=${7:-no} rrc=${8:-0}
  T=$(mktemp -d -p "$W" ecase.XXXX) || return 1
  mkdir -p "$T/bin" "$T/state" "$(dirname "$T/data/user/10/$CALREL")"
  if [ "$db" = yes ]; then printf 'caldb' > "$T/data/user/10/$CALREL"; printf 'calwal' > "$T/data/user/10/$CALREL-wal"; fi
  if [ "$tool" = yes ]; then
    cat > "$T/bin/nowhere_db_fix" <<EOF
#!/bin/sh
echo "tool \$1" >> "$T/calls"
case "\$2" in "$T/state/recbase-event/"*) echo "staged in the stage" >> "$T/calls" ;; esac
[ -f "\$2" ] && echo "staged db \$(cat "\$2")" >> "$T/calls"
[ -f "\$2-wal" ] && echo "staged wal \$(cat "\$2-wal")" >> "$T/calls"
printf '%s\n' 'event-row-fixture' 'end 1 0'
EOF
    chmod +x "$T/bin/nowhere_db_fix"
  fi
  cat > "$T/agent" <<EOF
#!/bin/sh
echo "agent \$1 \$2 \$3 \$4 \$5" >> "$T/calls"
if [ "\$1" = restore ]; then mkdir -p "\$5" && echo set > "\$5/event.set"; exit $rrc; fi
echo "agent env set=\${NOWHERE_REC_SET-unset} rc=\${NOWHERE_REC_SET_RC-unset}" >> "$T/calls"
[ -f "\${NOWHERE_REC_SET:-/nonexistent}/event.set" ] && echo "agent sees the restored event.set" >> "$T/calls"
in=\$(cat)
if [ -z "\$in" ]; then echo "agent stdin empty" >> "$T/calls"; else echo "agent stdin \$in" | tr '\t\n' ' _' >> "$T/calls"; echo >> "$T/calls"; fi
echo "rec base event: stub"
exit $arc
EOF
  chmod +x "$T/agent"
  sed -e "s#/data/#$T/data/#g" -e "s#/system/bin/nowhere_db_fix#$T/bin/nowhere_db_fix#g" "$fn" > "$T/fn"
  {
    printf 'LOG="%s/log"; STATE="%s/state"; AGENT="%s/agent"; name="rbprof"; pass="rbpass"; uid=7; _se_v=""; _fh_v=""\n' "$T" "$T" "$T"
    case "$mode" in unset) printf 'unset NOWHERE_CONVERGE\n' ;; *) printf 'NOWHERE_CONVERGE="%s"\n' "$mode" ;; esac
    printf 'pw() { printf "%%s\\n" "%s/pw.$1"; }\n' "$T"
    printf 'pwv() { [ -z "$1" ] || pw "$1"; }\n'
    printf 'cp() { echo "cp" >> "%s/calls"; case "%s:$1" in db:*calendar.db|wal:*-wal) return 1 ;; esac; command cp "$@"; }\n' "$T" "$cpf"
    cat "$T/fn"
    printf 'rec_base_event 10; echo "$?" > "%s/rc"; echo "$name|$pass|$uid" > "%s/globals"\n' "$T" "$T"
  } > "$T/run.sh"
  : > "$T/log"
  if [ "${sh##*/}" = bash ]; then "$sh" --posix "$T/run.sh" >/dev/null 2>&1 </dev/null
  else "$sh" "$T/run.sh" >/dev/null 2>&1 </dev/null; fi
  return 0
}

# ecases <shell> <fn file> <quiet>: I1-I3, as cases does for R1-R4.
ecases() {
  local sh=$1 fn=$2 quiet=$3 n=0 m c x r
  FAILED=
  chk() {
    if [ "$1" = 0 ]; then [ -n "$quiet" ] || echo "  ok    [$sh] $2"
    else [ -n "$quiet" ] || echo "  FAIL  [$sh] $2"; n=$((n + 1)); FAILED="$FAILED|$2"; fi
  }
  t() { if "$@"; then echo 0; else echo 1; fi; }
  for m in unset 0 yes; do
    run_ecase "$sh" "$fn" "$m" yes yes || return 99
    chk "$(t [ ! -e "$T/calls" ])" "I1 off ($m): nothing runs"
    chk "$(t [ ! -s "$T/log" ])" "I1 off ($m): no line"
    chk "$(t [ ! -e "$T/state/recbase-event" ])" "I1 off ($m): no stage"
    chk "$(t [ "$(cat "$T/rc")" = 0 ])" "I1 off ($m): returns 0"
  done
  for m in measure 1; do
    run_ecase "$sh" "$fn" "$m" yes yes || return 99
    chk "$(t calls "tool calendar-rows")" "I2 on ($m): the tool reads the calendar rows"
    chk "$(t calls "staged in the stage")" "I2 on ($m): the tool reads a copy in the stage"
    chk "$(t calls "staged db caldb")" "I2 on ($m): the copy is the CE db"
    chk "$(t calls "staged wal calwal")" "I2 on ($m): the -wal is staged beside it"
    chk "$(t calls "agent rec-base s3 $T/pw.rbprof $T/pw.rbpass event")" "I2 on ($m): the agent runs rec-base event with the name file and the pass file"
    chk "$(t calls "agent stdin event-row-fixture_end 1 0")" "I2 on ($m): the agent reads the tool's rows"
    chk "$(t [ ! -e "$T/state/recbase-event" ])" "I2 on ($m): the stage is gone after the call"
    if [ "$m" = 1 ]; then x=" set=0"; else x=""; fi
    chk "$(t logged "[roamd] rec base event: rc=0$x (user 10)")" "I2 on ($m): roamd logs rc=0$x"
    chk "$(t [ "$(cat "$T/rc")" = 0 ])" "I2 on ($m): returns 0"
    chk "$(t [ "$(cat "$T/globals")" = "rbprof|rbpass|7" ])" "I2 on ($m): name, pass and uid are unchanged"
  done
  run_ecase "$sh" "$fn" measure yes yes 3 || return 99
  chk "$(t logged "[roamd] rec base event: rc=3 (user 10)")" "I2 on, agent exit 3: roamd logs rc=3"
  chk "$(t [ "$(cat "$T/rc")" = 0 ])" "I2 on, agent exit 3: returns 0"
  chk "$(t [ ! -e "$T/state/recbase-event" ])" "I2 on, agent exit 3: the stage is gone after the call"
  run_ecase "$sh" "$fn" 1 no yes || return 99
  chk "$(t logged "[roamd] rec base event: unread no-db set=0 (user 10)")" "I3 no db: unread no-db"
  chk "$(t calls "agent rec-base s3 $T/pw.rbprof $T/pw.rbpass event")" "I3 no db: the agent runs rec-base event"
  chk "$(t calls "agent stdin empty")" "I3 no db: the agent runs on an empty stdin"
  chk "$(t [ ! -e "$T/state/recbase-event" ])" "I3 no db: no stage"
  chk "$(t [ "$(cat "$T/rc")" = 0 ])" "I3 no db: returns 0"
  run_ecase "$sh" "$fn" measure yes no || return 99
  chk "$(t logged "[roamd] rec base event: unread no-tool (user 10)")" "I3 no tool: unread no-tool"
  chk "$(t calls "agent stdin empty")" "I3 no tool: the agent runs on an empty stdin"
  chk "$(t [ ! -e "$T/state/recbase-event" ])" "I3 no tool: no stage"
  chk "$(t [ "$(cat "$T/rc")" = 0 ])" "I3 no tool: returns 0"
  for c in db wal; do
    run_ecase "$sh" "$fn" measure yes yes 0 "$c" || return 99
    chk "$(t logged "[roamd] rec base event: unread copy (user 10)")" "I3 copy of the $c fails: unread copy"
    chk "$(t [ "$(grep -c 'tool ' "$T/calls")" = 0 ])" "I3 copy of the $c fails: the tool does not run"
    chk "$(t calls "agent stdin empty")" "I3 copy of the $c fails: the agent runs on an empty stdin"
    chk "$(t [ ! -e "$T/state/recbase-event" ])" "I3 copy of the $c fails: no stage"
  done
  # NWP-20261229-04: I5 mode 1 restores `#rec` into $STATE/recset-event first and hands rec-base NOWHERE_REC_SET and
  # NOWHERE_REC_SET_RC on every path; the dir is gone after. I6 measure: no restore, no variable, today's line.
  for r in 0 1; do
    run_ecase "$sh" "$fn" 1 yes yes 0 no "$r" || return 99
    chk "$(t calls "agent restore s3 $T/pw.rbprof#rec $T/pw.rbpass $T/state/recset-event")" "I5 mode 1 (restore $r): the agent restores #rec into recset-event, name and pass by file"
    chk "$(t before "agent restore" "tool calendar-rows")" "I5 mode 1 (restore $r): the #rec restore runs before the db is read"
    chk "$(t calls "agent env set=$T/state/recset-event rc=$r")" "I5 mode 1 (restore $r): rec-base gets NOWHERE_REC_SET and NOWHERE_REC_SET_RC=$r"
    chk "$(t calls "agent sees the restored event.set")" "I5 mode 1 (restore $r): the restored set is there when rec-base runs"
    chk "$(t calls "agent stdin event-row-fixture_end 1 0")" "I5 mode 1 (restore $r): rec-base still reads the tool's rows"
    chk "$(t grep -qx "\[roamd\] rec base event: rc=0 set=$r (user 10)" "$T/log")" "I5 mode 1 (restore $r): the line ends set=$r"
    chk "$(t [ ! -e "$T/state/recset-event" ])" "I5 mode 1 (restore $r): the #rec dir is gone"
    chk "$(t [ ! -e "$T/state/recbase-event" ])" "I5 mode 1 (restore $r): the stage is gone"
    run_ecase "$sh" "$fn" 1 no yes 0 no "$r" || return 99
    chk "$(t calls "agent env set=$T/state/recset-event rc=$r")" "I5 mode 1, no db (restore $r): rec-base gets NOWHERE_REC_SET"
    chk "$(t calls "agent sees the restored event.set")" "I5 mode 1, no db (restore $r): the restored set is there when rec-base runs"
    chk "$(t calls "agent stdin empty")" "I5 mode 1, no db (restore $r): rec-base runs on an empty stdin"
    chk "$(t grep -qx "\[roamd\] rec base event: unread no-db set=$r (user 10)" "$T/log")" "I5 mode 1, no db (restore $r): the line ends set=$r"
    chk "$(t [ ! -e "$T/state/recset-event" ])" "I5 mode 1, no db (restore $r): the #rec dir is gone"
  done
  run_ecase "$sh" "$fn" 1 yes no 0 no 1 || return 99
  chk "$(t calls "agent env set=$T/state/recset-event rc=1")" "I5 mode 1, no tool: rec-base gets NOWHERE_REC_SET and NOWHERE_REC_SET_RC=1"
  chk "$(t calls "agent stdin empty")" "I5 mode 1, no tool: rec-base runs on an empty stdin"
  chk "$(t grep -qx '\[roamd\] rec base event: unread no-tool set=1 (user 10)' "$T/log")" "I5 mode 1, no tool: the line ends set=1"
  chk "$(t [ ! -e "$T/state/recset-event" ])" "I5 mode 1, no tool: the #rec dir is gone"
  for c in db wal; do
    run_ecase "$sh" "$fn" 1 yes yes 0 "$c" 0 || return 99
    chk "$(t calls "agent env set=$T/state/recset-event rc=0")" "I5 mode 1, copy of the $c fails: rec-base gets NOWHERE_REC_SET and NOWHERE_REC_SET_RC=0"
    chk "$(t calls "agent stdin empty")" "I5 mode 1, copy of the $c fails: rec-base runs on an empty stdin"
    chk "$(t grep -qx '\[roamd\] rec base event: unread copy set=0 (user 10)' "$T/log")" "I5 mode 1, copy of the $c fails: the line ends set=0"
    chk "$(t [ ! -e "$T/state/recset-event" ])" "I5 mode 1, copy of the $c fails: the #rec dir is gone"
    chk "$(t [ ! -e "$T/state/recbase-event" ])" "I5 mode 1, copy of the $c fails: the stage is gone"
  done
  for x in "yes yes" "no yes" "yes no"; do
    set -- $x
    run_ecase "$sh" "$fn" measure "$1" "$2" || return 99
    chk "$(t [ "$(grep -c 'agent restore' "$T/calls" 2>/dev/null)" = 0 ])" "I6 measure (db $1, tool $2): no restore"
    chk "$(t calls "agent env set=unset rc=unset")" "I6 measure (db $1, tool $2): no NOWHERE_REC_* env"
    case "$1$2" in yesyes) r="rc=0" ;; noyes) r="unread no-db" ;; *) r="unread no-tool" ;; esac
    chk "$(t [ "$(grep '^\[roamd\]' "$T/log")" = "[roamd] rec base event: $r (user 10)" ])" "I6 measure (db $1, tool $2): the line is today's, byte for byte"
    chk "$(t [ ! -e "$T/state/recset-event" ])" "I6 measure (db $1, tool $2): no #rec dir"
  done
  return "$n"
}

# ---------------------------------------------------------------------------------------------------- the sign-in region
REG=$(mktemp -p "$W" region.XXXX) || exit 2
awk 'p == "      DEDIR=\"/data/user_de/$uid\"" && $0 == "      _derc=skip; _derl=\"\"" {f = 1; print p}
     f {print}
     f && /^        rec_base_call "\$uid"/ {g = 1}
     g && $0 == "      fi" {exit}
     {p = $0}' "$ROAMD" > "$REG"
if ! grep -q '^      if \[ -n "\$_dpid" \]; then$' "$REG" || ! grep -qF 'restore s3 "$(pw "${name}#de")"' "$REG" \
   || ! grep -q '^        rec_base_call "\$uid"' "$REG" || ! grep -q '^        rec_base_sms "\$uid"' "$REG"; then
  echo "FAIL: could not extract the #de wait .. rec_base_sms region from $ROAMD"; exit 2
fi
REALAGENT="$W/agent.real"
if ! out=$(go build -o "$REALAGENT" . 2>&1); then echo "FAIL: the agent does not build"; head -5 <<<"$out"; exit 2; fi

# grun <shell> <fn file> <sms fn file> <region file> <mode> <lane yes|no> <calls yes|no>: sets T. The #de restore
# (lane D's job, or the stub agent's `restore` in the foreground) places the db and its -wal only when <calls> is yes,
# and only at its end; NWP-20261224-04: the CE mmssms.db likewise.
grun() {
  local sh=$1 fn=$2 sfn=$3 reg=$4 mode=$5 lane=$6 have=$7
  T=$(mktemp -d -p "$W" g.XXXX) || return 1
  mkdir -p "$T/bin" "$T/state" "$T/st" "$T/lanes" "$T/data/user_de/10" "$T/data/user/10"
  cat > "$T/place" <<EOF
#!/bin/sh
# the #de restore's end: the CE call log is in place by now (NWP-20261201-47)
echo "de restore ended" >> "$T/calls"
[ "$have" = yes ] || exit 0
mkdir -p "$T/$(dirname "$DBREL")"
printf 'db' > "$T/$DBREL"; printf 'wal' > "$T/$DBREL-wal"
mkdir -p "$T/data/user/10/$(dirname "$SMSREL")"
printf 'smsdb' > "$T/data/user/10/$SMSREL"
EOF
  cat > "$T/bin/nowhere_db_fix" <<EOF
#!/bin/sh
echo "tool \$1" >> "$T/calls"
case "\$1" in
  calllog-rows)
    [ "\$(cat "\$2" 2>/dev/null)" = db ] && [ -f "\$2-wal" ] || exit 1
    printf '%s\n' '$(printf '%s' "$ROWS" | sed -n 1p)' 'end 1' ;;
  sms-rows)
    [ "\$(cat "\$2" 2>/dev/null)" = smsdb ] || exit 1
    printf '%s\n' 'sms-row-fixture' 'end 1' ;;
esac
exit 0
EOF
  cat > "$T/agent" <<EOF
#!/bin/sh
case "\$1" in
  restore)
    # NWP-20261225-04: rec_base_call's `#rec` restore (mode 1) places nothing; only the #de restore places the db
    case "\$3" in *"#rec") echo "agent restore #rec" >> "$T/calls"; exit 0 ;; esac
    echo "agent restore \$3" >> "$T/calls"; sh "$T/place"; exit 0 ;;
  rec-base) ;;
  *) echo "agent \$1" >> "$T/calls"; exit 0 ;;
esac
in=\$(cat)
if [ "\$5" = sms ]; then
  # NWP-20261224-04: kind sms is CV4b's; this stub answers it, with rows or on an empty stdin
  if [ -z "\$in" ]; then echo "agent rec-base sms stdin empty" >> "$T/calls"; echo "rec base sms: unread empty"; exit 0; fi
  n=\$(printf '%s\n' "\$in" | sed -n 's/^end //p')
  echo "agent rec-base sms rows \$n" >> "$T/calls"
  echo "rec base sms: rows=\$n"
  exit 0
fi
if [ -z "\$in" ]; then
  echo "agent rec-base stdin empty" >> "$T/calls"
  exec "$REALAGENT" "\$@" </dev/null
fi
n=\$(printf '%s\n' "\$in" | sed -n 's/^end //p')
echo "agent rec-base rows \$n" >> "$T/calls"
echo "v=1 recbase kind=call rows=\$n dup=0 field_bytes=1 table_bytes=1" >> "\$NOWHERE_SIGNIN_SUMMARY"
echo "rec base call: rows=\$n dup=0 field_bytes=1 table_bytes=1"
EOF
  chmod +x "$T/bin/nowhere_db_fix" "$T/agent"
  {
    printf 'LOG="%s/log"; STATE="%s/state"; AGENT="%s/agent"; name="rbprof"; pass="rbpass"; _se_v=""; _fh_v=""\n' "$T" "$T" "$T"
    printf 'uid=10; USERDIR="%s/data/user/10"; _inlanes="%s/lanes"; _inshare=""; _innet=""; _cerp=""; _spid=""; _dpid=""\n' "$T" "$T"
    printf 'unset NOWHERE_PROGRESS; export NOWHERE_STATE="%s/st" NOWHERE_SIGNIN_SUMMARY="%s/summary"\n' "$T" "$T"
    case "$mode" in unset) printf 'unset NOWHERE_CONVERGE\n' ;; *) printf 'export NOWHERE_CONVERGE="%s"\n' "$mode" ;; esac
    printf 'pw() { printf "%%s\\n" "%s/pw.$1"; }\n' "$T"
    printf 'pwv() { [ -z "$1" ] || pw "$1"; }\n'
    # the first _ms is the lane wait's: it releases lane D's job, whose end places the db
    printf '_ms() { [ -e "%s/release" ] || : > "%s/release"; echo 1; }\n' "$T" "$T"
    printf '_tlog() { :; }\n_pc() { _PC=""; }\n_ssum() { :; }\nrestorecon() { :; }\nod_park_var() { :; }\n'
    printf 'remap_per_pkg() { echo "reown $1" >> "%s/calls"; }\n' "$T"
    printf 'acct_restore() { return 0; }\n'
    printf 'rec_base_contact() { :; }\n'   # NWP-20261225-06: H1-H4 cover the helper; the region only reaches its call
    printf 'rec_base_event() { :; }\n'   # NWP-20261225-08: the region reaches rec_base_event; ecases run the real one
    sed -e "s#/data/#$T/data/#g" -e "s#/system/bin/nowhere_db_fix#$T/bin/nowhere_db_fix#g" "$fn"
    sed -e "s#/data/#$T/data/#g" -e "s#/system/bin/nowhere_db_fix#$T/bin/nowhere_db_fix#g" "$sfn"
    if [ "$lane" = yes ]; then
      printf '{ i=0; while [ ! -e "%s/release" ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done\n' "$T"
      printf '  echo "lane D restore" >> "%s/calls"; sh "%s/place"; echo 0 > "%s/lanes/D"; } &\n_dpid=$!\n' "$T" "$T" "$T"
    fi
    sed -e "s#/data/#$T/data/#g" -e "s#/system/bin/nowhere_db_fix#$T/bin/nowhere_db_fix#g" "$reg"
    printf 'echo "$?" > "%s/rc"\n' "$T"
  } > "$T/run.sh"
  : > "$T/log"
  if [ "${sh##*/}" = bash ]; then "$sh" --posix "$T/run.sh" >/dev/null 2>&1
  else "$sh" "$T/run.sh" >/dev/null 2>&1; fi
  return 0
}

# before <a> <b>: the first line holding a comes before the first line holding b in $T/calls
before() {
  local a b
  a=$(grep -nF -- "$1" "$T/calls" 2>/dev/null | head -1 | cut -d: -f1)
  b=$(grep -nF -- "$2" "$T/calls" 2>/dev/null | head -1 | cut -d: -f1)
  [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]
}
count() { local c; c=$(grep -cF -- "$1" "$T/log" 2>/dev/null); echo "${c:-0}"; }

# gcases <shell> <fn file> <sms fn file> <region file> <quiet>: G1-G4, as cases does for R1-R4.
gcases() {
  local sh=$1 fn=$2 sfn=$3 reg=$4 quiet=$5 n=0 m g
  FAILED=
  chk() {
    if [ "$1" = 0 ]; then [ -n "$quiet" ] || echo "  ok    [$sh] $2"
    else [ -n "$quiet" ] || echo "  FAIL  [$sh] $2"; n=$((n + 1)); FAILED="$FAILED|$2"; fi
  }
  t() { if "$@"; then echo 0; else echo 1; fi; }
  for g in "G1 lane-D measure yes" "G2 no-lane-D 1 no"; do
    set -- $g
    grun "$sh" "$fn" "$sfn" "$reg" "$3" "$4" yes || return 99
    m="$1 $2"
    chk "$(t before "de restore ended" "tool calllog-rows")" "$m: the #de restore ends before the call log is read"
    chk "$(t before "reown $T/data/user_de/10" "tool calllog-rows")" "$m: the DE reown runs before the call log is read"
    chk "$(t calls "agent rec-base rows 1")" "$m: the agent gets the restored row"
    chk "$(t grep -qx 'v=1 recbase kind=call rows=1 dup=0 field_bytes=1 table_bytes=1' "$T/summary" 2>/dev/null)" "$m: the summary holds the recbase line, rows=1"
    if [ "$3" = 1 ]; then   # NWP-20261225-04: mode 1 restores #rec first, and the line says its code
      chk "$(t calls "agent restore #rec")" "$m: the #rec restore runs"
      chk "$(t before "agent restore #rec" "tool calllog-rows")" "$m: the #rec restore runs before the call log is read"
      chk "$(t logged "[roamd] rec base call: rc=0 set=0 (user 10)")" "$m: roamd logs rc=0 set=0"
    else
      chk "$(t [ "$(grep -c 'agent restore #rec' "$T/calls")" = 0 ])" "$m: no #rec restore"
      chk "$(t logged "[roamd] rec base call: rc=0 (user 10)")" "$m: roamd logs rc=0"
    fi
    chk "$(t [ ! -e "$T/state/recset" ])" "$m: the #rec stage is gone"
    chk "$(t [ ! -e "$T/state/recbase" ])" "$m: the stage is gone"
    chk "$(t [ "$(cat "$T/rc" 2>/dev/null)" = 0 ])" "$m: the region ends 0"
    chk "$(t before "tool calllog-rows" "tool sms-rows")" "$m: call runs before sms"
    chk "$(t before "reown $T/data/user_de/10" "tool sms-rows")" "$m: the DE reown runs before the SMS db is read"
    chk "$(t calls "agent rec-base sms rows 1")" "$m: the sms agent gets the restored row"
    if [ "$3" = 1 ]; then   # NWP-20261228-06: rec_base_sms restores #rec too in mode 1
      chk "$(t logged "[roamd] rec base sms: rc=0 db=ce set=0 (user 10)")" "$m: roamd logs sms rc=0 db=ce"
    else
      chk "$(t logged "[roamd] rec base sms: rc=0 db=ce (user 10)")" "$m: roamd logs sms rc=0 db=ce"
    fi
    chk "$(t [ ! -e "$T/state/recset-sms" ])" "$m: the SMS #rec dir is gone"
    chk "$(t [ ! -e "$T/state/recbase-sms" ])" "$m: the SMS stage is gone"
  done
  grun "$sh" "$fn" "$sfn" "$reg" measure yes no || return 99
  chk "$(t [ "$(count "[roamd] rec base call: unread")" = 1 ])" "G3 no call log: one roamd reason"
  chk "$(t logged "[roamd] rec base call: unread no-db (user 10)")" "G3 no call log: roamd says no-db"
  chk "$(t calls "agent rec-base stdin empty")" "G3 no call log: the agent runs on an empty stdin"
  chk "$(t [ "$(count "rec base call: unread empty")" = 1 ])" "G3 no call log: the agent says unread empty"
  chk "$(t [ "$(count "unread parse")" = 0 ])" "G3 no call log: no unread parse"
  chk "$(t [ ! -e "$T/summary" ])" "G3 no call log: no summary line"
  chk "$(t logged "[roamd] rec base sms: unread no-db db=none (user 10)")" "G3 no SMS db: roamd says no-db db=none"
  chk "$(t calls "agent rec-base sms stdin empty")" "G3 no SMS db: the agent runs on an empty stdin"
  grun "$sh" "$fn" "$sfn" "$reg" unset yes yes || return 99
  chk "$(t calls "de restore ended")" "G4 off: the region ran"
  chk "$(t [ "$(grep -c 'rec-base\|calllog-rows' "$T/calls")" = 0 ])" "G4 off: no rec-base, no call log read"
  chk "$(t [ "$(count "rec base")" = 0 ])" "G4 off: no rec base line"
  chk "$(t [ ! -e "$T/summary" ])" "G4 off: no summary"
  chk "$(t [ "$(grep -c 'calllog-rows\|sms-rows' "$T/calls")" = 0 ])" "G4 off: neither helper ran"
  return "$n"
}

# ---------------------------------------------------------------------------------------------------- rec_save_call
# NWP-20261225-04: rec_save_call, run as rec_base_call is. run_lcase <shell> <fn file> <mode> <db yes|no> <tool yes|no>
# <save rc> <out yes|no> <push rc> [commit rc] [restore rc] [copy fails: no|db|wal|sdb|through|repair]: sets T. The stub
# agent's `restore` leaves the files LSET names in its destination (`<file>` holds `r-<file>`; a name ending in `/` is a
# directory); `rec-save ... call` records its env, what out/ holds and its stdin, writes out/call.set (`newset`) when
# <out> is yes, removes the files LCRM names from out/ and exits <save rc>; `push` records its arguments, the two carry
# pins and every file of out/ with its bytes; `rec-save ... commit` exits [commit rc]. The helper runs with uid=7 set, as
# the `out` op has it. NWP-20261228-06 (the texts' save): LSMS (no|ce|de|both) places mmssms.db (`cedb`/`dedb`, -wal
# `cewal`/`dewal`); `rec-save ... sms` records as the call kind does, writes out/sms.set (`newsms`) when LSOUT is yes,
# removes the files LSRM names and exits LSRC. Copy fails: sdb the text db; through every copy out of in/; repair a copy
# out of in/ after a writer ran. Each writer stub drops its kind's pending base ($T/pend-<kind>) on entry; on an empty
# stdin it records `agent drop <kind> pending` and exits 1, else it makes the pending base on an exit 0; the commit
# moves each pending base to $T/base-<kind>. $T/src.call and $T/prc, when present, override the call writer's and the
# push's exit codes, and LBETWEEN (shell, $T set) runs between two saves. lreset sets the defaults (LSET call.set, no
# text db, one save). NWP-20261229-04 (the contacts' and the calendar's save): LCDB and LEDB (yes|no) place contacts2.db
# (`ctdb`, -wal `ctwal`) and calendar.db (`caldb`, -wal `calwal`); `rec-save ... contact` and `... event` record as the
# call kind does, write out/<kind>.set (`newcontact`, `newevent`) when LCOUT / LEOUT is yes, remove the files LKRM /
# LERM names and exit LCRC / LERC. Copy fails: cdb the contacts db, edb the calendar db. lreset: neither db.
lreset() { LSET="call.set"; LSMS=no; LSRC=0; LSOUT=yes; LCRM=""; LSRM=""; LBETWEEN=""; LCDB=no; LEDB=no; LCRC=0; LCOUT=yes; LKRM=""; LERC=0; LEOUT=yes; LERM=""; }
lreset
run_lcase() {
  local sh=$1 fn=$2 mode=$3 db=$4 tool=$5 src=$6 ow=$7 prc=$8 crc=${9:-0} rrc=${10:-0} cpf=${11:-no}
  T=$(mktemp -d -p "$W" lcase.XXXX) || return 1
  mkdir -p "$T/bin" "$T/state" "$(dirname "$T/$DBREL")" "$(dirname "$T/data/user/10/$SMSREL")" "$(dirname "$T/data/user_de/10/$SMSREL")"
  if [ "$db" = yes ]; then printf 'db' > "$T/$DBREL"; printf 'wal' > "$T/$DBREL-wal"; fi
  case "$LSMS" in ce|both) printf 'cedb' > "$T/data/user/10/$SMSREL"; printf 'cewal' > "$T/data/user/10/$SMSREL-wal" ;; esac
  case "$LSMS" in de|both) printf 'dedb' > "$T/data/user_de/10/$SMSREL"; printf 'dewal' > "$T/data/user_de/10/$SMSREL-wal" ;; esac
  mkdir -p "$(dirname "$T/data/user/10/$CTREL")" "$(dirname "$T/data/user/10/$CALREL")"
  if [ "$LCDB" = yes ]; then printf 'ctdb' > "$T/data/user/10/$CTREL"; printf 'ctwal' > "$T/data/user/10/$CTREL-wal"; fi
  if [ "$LEDB" = yes ]; then printf 'caldb' > "$T/data/user/10/$CALREL"; printf 'calwal' > "$T/data/user/10/$CALREL-wal"; fi
  if [ "$tool" = yes ]; then
    cat > "$T/bin/nowhere_db_fix" <<EOS
#!/bin/sh
echo "tool \$1" >> "$T/calls"
case "\$2" in "$T/state/recsave/"*) echo "staged in the stage" >> "$T/calls" ;; esac
[ -f "\$2" ] && echo "staged db \$(cat "\$2")" >> "$T/calls"
[ -f "\$2-wal" ] && echo "staged wal \$(cat "\$2-wal")" >> "$T/calls"
case "\$1" in
  sms-rows) printf '%s\n' 'sms-row-fixture' 'end 1' ;;
  contacts-rows) printf '%s\n' 'contact-row-fixture' 'end 1 0' ;;
  calendar-rows) printf '%s\n' 'event-row-fixture' 'end 1 0' ;;
  *) printf '%s\n' 'call-row-fixture' 'end 1' ;;
esac
EOS
    chmod +x "$T/bin/nowhere_db_fix"
  fi
  cat > "$T/agent" <<EOS
#!/bin/sh
case "\$1 \$5" in
  "restore "*)
    echo "agent restore \$2 \$3 \$4 \$5" >> "$T/calls"; mkdir -p "\$5" || exit 9
    for f in $LSET; do case "\$f" in */) mkdir -p "\$5/\$f" ;; *) echo "r-\$f" > "\$5/\$f" ;; esac; done
    exit $rrc ;;
  "rec-save call")
    rm -f "$T/pend-call"; _in=\$(cat)
    if [ -z "\$_in" ]; then echo "agent drop call pending \$2 \$3 \$4 out=\${NOWHERE_REC_OUT-unset}" >> "$T/calls"; exit 1; fi
    echo "agent rec-save call \$2 \$3 \$4 env set=\${NOWHERE_REC_SET-unset} rc=\${NOWHERE_REC_SET_RC-unset} out=\${NOWHERE_REC_OUT-unset}" >> "$T/calls"
    [ -d "\${NOWHERE_REC_OUT:-/nonexistent}" ] && [ -z "\$(ls -A "\$NOWHERE_REC_OUT")" ] && echo "agent rec-save out empty" >> "$T/calls"
    [ -d "\${NOWHERE_REC_OUT:-/nonexistent}" ] && echo "agent rec-save call out holds \$(ls -A "\$NOWHERE_REC_OUT" | sort | tr '\n' ' ')" >> "$T/calls"
    echo "agent rec-save stdin \$(printf '%s\n' "\$_in" | tr '\n' '_')" >> "$T/calls"
    [ "$ow" = yes ] && echo newset > "\$NOWHERE_REC_OUT/call.set"
    for f in $LCRM; do rm -f "\$NOWHERE_REC_OUT/\$f"; done
    : > "$T/wdone"
    echo "rec save call: stub"
    _rc=$src; [ ! -f "$T/src.call" ] || _rc=\$(cat "$T/src.call")
    [ "\$_rc" != 0 ] || echo pend > "$T/pend-call"
    exit "\$_rc" ;;
  "rec-save sms")
    rm -f "$T/pend-sms"; _in=\$(cat)
    if [ -z "\$_in" ]; then echo "agent drop sms pending \$2 \$3 \$4 out=\${NOWHERE_REC_OUT-unset}" >> "$T/calls"; exit 1; fi
    echo "agent rec-save sms \$2 \$3 \$4 env set=\${NOWHERE_REC_SET-unset} rc=\${NOWHERE_REC_SET_RC-unset} out=\${NOWHERE_REC_OUT-unset}" >> "$T/calls"
    [ -d "\${NOWHERE_REC_OUT:-/nonexistent}" ] && echo "agent rec-save sms out holds \$(ls -A "\$NOWHERE_REC_OUT" | sort | tr '\n' ' ')" >> "$T/calls"
    echo "agent rec-save sms stdin \$(printf '%s\n' "\$_in" | tr '\n' '_')" >> "$T/calls"
    [ "$LSOUT" = yes ] && echo newsms > "\$NOWHERE_REC_OUT/sms.set"
    for f in $LSRM; do rm -f "\$NOWHERE_REC_OUT/\$f"; done
    : > "$T/wdone"
    echo "rec save sms: stub"
    [ "$LSRC" != 0 ] || echo pend > "$T/pend-sms"
    exit $LSRC ;;
  "rec-save contact"|"rec-save event")
    k=\$5
    case "\$k" in contact) _rc=$LCRC; _ow=$LCOUT; _rm="$LKRM" ;; *) _rc=$LERC; _ow=$LEOUT; _rm="$LERM" ;; esac
    rm -f "$T/pend-\$k"; _in=\$(cat)
    if [ -z "\$_in" ]; then echo "agent drop \$k pending \$2 \$3 \$4 out=\${NOWHERE_REC_OUT-unset}" >> "$T/calls"; exit 1; fi
    echo "agent rec-save \$k \$2 \$3 \$4 env set=\${NOWHERE_REC_SET-unset} rc=\${NOWHERE_REC_SET_RC-unset} out=\${NOWHERE_REC_OUT-unset}" >> "$T/calls"
    [ -d "\${NOWHERE_REC_OUT:-/nonexistent}" ] && echo "agent rec-save \$k out holds \$(ls -A "\$NOWHERE_REC_OUT" | sort | tr '\n' ' ')" >> "$T/calls"
    echo "agent rec-save \$k stdin \$(printf '%s\n' "\$_in" | tr '\n' '_')" >> "$T/calls"
    [ "\$_ow" = yes ] && echo "new\$k" > "\$NOWHERE_REC_OUT/\$k.set"
    for f in \$_rm; do rm -f "\$NOWHERE_REC_OUT/\$f"; done
    : > "$T/wdone"
    echo "rec save \$k: stub"
    [ "\$_rc" != 0 ] || echo pend > "$T/pend-\$k"
    exit "\$_rc" ;;
  "rec-save commit")
    echo "agent rec-save commit \$2 \$3 \$4" >> "$T/calls"
    for k in call sms contact event; do if [ -f "$T/pend-\$k" ]; then mv "$T/pend-\$k" "$T/base-\$k"; echo "agent commit advanced \$k" >> "$T/calls"; fi; done
    exit $crc ;;
  "push "*)
    echo "agent push \$2 \$3 \$4 \$5 ce=\${NOWHERE_CARRY_ESSENTIAL-unset} cem=\${NOWHERE_CARRY_ESSENTIAL_MEDIA-unset}" >> "$T/calls"
    [ "\$(cat "\$5/call.set" 2>/dev/null)" = newset ] && echo "agent push sees the new set" >> "$T/calls"
    echo "agent push files \$(ls -A "\$5" | sort | tr '\n' ' ')" >> "$T/calls"
    for f in \$(ls -A "\$5" | sort); do [ -f "\$5/\$f" ] && echo "agent push file \$f=\$(cat "\$5/\$f")" >> "$T/calls"; done
    [ ! -f "$T/prc" ] || exit "\$(cat "$T/prc")"
    exit $prc ;;
esac
echo "agent other \$1" >> "$T/calls"
exit 0
EOS
  chmod +x "$T/agent"
  sed -e "s#/data/#$T/data/#g" -e "s#/system/bin/nowhere_db_fix#$T/bin/nowhere_db_fix#g" "$fn" > "$T/fn"
  {
    printf 'LOG="%s/log"; STATE="%s/state"; AGENT="%s/agent"; name="rbprof"; pass="rbpass"; uid=7; _se_v=""; _fh_v=""\n' "$T" "$T" "$T"
    case "$mode" in unset) printf 'unset NOWHERE_CONVERGE\n' ;; *) printf 'NOWHERE_CONVERGE="%s"\n' "$mode" ;; esac
    printf 'pw() { printf "%%s\\n" "%s/pw.$1"; }\n' "$T"
    printf 'pwv() { [ -z "$1" ] || pw "$1"; }\n'
    printf 'cp() { echo "cp ${1##*/}" >> "%s/calls"; case "%s:$1" in db:*calllog.db|wal:*-wal|sdb:*mmssms.db|cdb:*contacts2.db|edb:*calendar.db|through:*/recsave/in/*) return 1 ;; repair:*/recsave/in/*) [ ! -e "%s/wdone" ] || return 1 ;; esac; command cp "$@"; }\n' "$T" "$cpf" "$T"
    cat "$T/fn"
    if [ -n "$LBETWEEN" ]; then printf 'T="%s"\nrec_save_call 10\n%s\n' "$T" "$LBETWEEN"; fi
    printf 'rec_save_call 10; echo "$?" > "%s/rc"; echo "$name|$pass|$uid" > "%s/globals"\n' "$T" "$T"
  } > "$T/run.sh"
  : > "$T/log"
  if [ "${sh##*/}" = bash ]; then "$sh" --posix "$T/run.sh" >/dev/null 2>&1 </dev/null
  else "$sh" "$T/run.sh" >/dev/null 2>&1 </dev/null; fi
  return 0
}

# lcases <shell> <fn file> <quiet>: L1-L6 and L8-L13, as cases does for R1-R4. L6 (the stage gone, the globals
# unchanged, the helper returns 0) is checked after every case.
lcases() {
  local sh=$1 fn=$2 quiet=$3 n=0 m c x r
  FAILED=
  chk() {
    if [ "$1" = 0 ]; then [ -n "$quiet" ] || echo "  ok    [$sh] $2"
    else [ -n "$quiet" ] || echo "  FAIL  [$sh] $2"; n=$((n + 1)); FAILED="$FAILED|$2"; fi
  }
  t() { if "$@"; then echo 0; else echo 1; fi; }
  l6() {
    chk "$(t [ ! -e "$T/state/recsave" ])" "L6 ($1): the stage is gone"
    chk "$(t [ "$(cat "$T/globals" 2>/dev/null)" = "rbprof|rbpass|7" ])" "L6 ($1): name, pass and uid are unchanged"
    chk "$(t [ "$(cat "$T/rc" 2>/dev/null)" = 0 ])" "L6 ($1): returns 0"
  }
  line() { chk "$(t [ "$(grep '^\[roamd\] rec save call:' "$T/log")" = "[roamd] rec save call: $1 (user 10)" ])" "$2: the line is \`$1\`"; }
  sline() { chk "$(t [ "$(grep '^\[roamd\] rec save sms:' "$T/log")" = "[roamd] rec save sms: $1 (user 10)" ])" "$2: the sms line is \`$1\`"; }
  kline() { chk "$(t [ "$(grep "^\[roamd\] rec save $1:" "$T/log")" = "[roamd] rec save $1: $2 (user 10)" ])" "$3: the $1 line is \`$2\`"; }
  npush() { grep -c '^agent push s3' "$T/calls" 2>/dev/null; }
  ncommit() { grep -c '^agent rec-save commit' "$T/calls" 2>/dev/null; }
  lreset
  for m in unset 0 measure yes; do
    run_lcase "$sh" "$fn" "$m" yes yes 0 yes 0 || return 99
    chk "$(t [ ! -e "$T/calls" ])" "L1 off ($m): nothing runs"
    chk "$(t [ ! -s "$T/log" ])" "L1 off ($m): no line"
    l6 "off $m"
  done
  run_lcase "$sh" "$fn" 1 yes yes 0 yes 0 || return 99
  chk "$(t calls "agent restore s3 $T/pw.rbprof#rec $T/pw.rbpass $T/state/recsave/in")" "L2 publish: the agent restores #rec into in/, name and pass by file"
  chk "$(t calls "tool calllog-rows")" "L2 publish: the tool reads the call log"
  chk "$(t calls "staged in the stage")" "L2 publish: the tool reads a copy in the stage"
  chk "$(t calls "staged db db")" "L2 publish: the copy is the call log"
  chk "$(t calls "staged wal wal")" "L2 publish: the -wal is staged beside it"
  chk "$(t calls "agent rec-save call s3 $T/pw.rbprof $T/pw.rbpass env set=$T/state/recsave/in rc=0 out=$T/state/recsave/out")" "L2 publish: rec-save call gets the bare name, the restored set, its code and out/"
  chk "$(t calls "agent rec-save call out holds call.set ")" "L2 publish: out/ holds the restored call.set when rec-save starts"
  chk "$(t calls "agent rec-save stdin call-row-fixture_end 1_")" "L2 publish: rec-save reads the tool's rows"
  chk "$(t calls "agent push s3 $T/pw.rbprof#rec $T/pw.rbpass $T/state/recsave/out ce=0 cem=0")" "L2 publish: out/ is pushed as #rec, both carry flags pinned 0"
  chk "$(t calls "agent push sees the new set")" "L2 publish: the push carries rec-save's call.set"
  chk "$(t calls "agent rec-save commit s3 $T/pw.rbprof $T/pw.rbpass")" "L2 publish: rec-save commit runs"
  chk "$(t before "agent restore" "tool calllog-rows")" "L2 publish: restore, then the rows"
  chk "$(t before "tool calllog-rows" "agent push")" "L2 publish: the rows, then the push"
  chk "$(t before "agent push" "agent rec-save commit")" "L2 publish: the push, then the commit"
  chk "$(t [ "$(grep -c 'rec-save sms\|sms-rows' "$T/calls")" = 0 ])" "L2 publish, no text db: no sms rec-save, no sms read"
  chk "$(t calls "agent drop sms pending s3 $T/pw.rbprof $T/pw.rbpass out=unset")" "L2 publish, no text db: the sms writer runs on an empty stdin, with no out/"
  line "set=0 rc=0 push=0 commit=0" "L2 publish"
  sline "unread no-db db=none" "L2 publish, no text db"
  l6 "publish"
  run_lcase "$sh" "$fn" 1 yes yes 3 yes 0 || return 99
  chk "$(t [ "$(grep -c 'agent push\|rec-save commit' "$T/calls")" = 0 ])" "L3 rc 3: no push, no commit"
  line "set=0 rc=3 push=- commit=-" "L3 rc 3"
  l6 "rc 3"
  run_lcase "$sh" "$fn" 1 yes yes 1 no 0 || return 99
  chk "$(t [ "$(grep -c 'agent push\|rec-save commit' "$T/calls")" = 0 ])" "L3 rc 1: no push, no commit"
  line "set=0 rc=1 push=- commit=-" "L3 rc 1"
  l6 "rc 1"
  LSET=""   # no #rec yet: out/ gets no restored call.set, so only rec-save's own call.set could publish
  run_lcase "$sh" "$fn" 1 yes yes 0 no 0 || return 99
  chk "$(t [ "$(grep -c 'agent push\|rec-save commit' "$T/calls")" = 0 ])" "L3 rc 0, no call.set: no push, no commit"
  line "set=0 rc=0 push=- commit=-" "L3 rc 0, no call.set"
  l6 "rc 0, no call.set"
  lreset
  run_lcase "$sh" "$fn" 1 yes yes 0 yes 4 || return 99
  chk "$(t calls "agent push s3")" "L4 push fails: the push ran"
  chk "$(t [ "$(grep -c 'rec-save commit' "$T/calls")" = 0 ])" "L4 push fails: no commit"
  line "set=0 rc=0 push=4 commit=-" "L4 push fails"
  l6 "push fails"
  run_lcase "$sh" "$fn" 1 yes yes 0 yes 0 6 5 || return 99
  chk "$(t calls "env set=$T/state/recsave/in rc=5 ")" "L4 restore 5, commit 6: rec-save gets NOWHERE_REC_SET_RC=5"
  line "set=5 rc=0 push=0 commit=6" "L4 restore 5, commit 6"
  l6 "restore 5, commit 6"
  run_lcase "$sh" "$fn" 1 no yes 0 yes 0 || return 99
  chk "$(t [ "$(grep -c 'rec-save\|agent push\|tool ' "$T/calls")" = 0 ])" "L5 no db: no rec-save, no push, no tool"
  chk "$(t calls "agent drop call pending s3 $T/pw.rbprof $T/pw.rbpass out=unset")" "L5 no db: the call writer runs on an empty stdin, with no out/"
  line "set=0 unread no-db push=- commit=-" "L5 no db"
  l6 "no db"
  run_lcase "$sh" "$fn" 1 yes no 0 yes 0 || return 99
  chk "$(t [ "$(grep -c 'rec-save\|agent push' "$T/calls")" = 0 ])" "L5 no tool: no rec-save, no push"
  line "set=0 unread no-tool push=- commit=-" "L5 no tool"
  l6 "no tool"
  for c in db wal; do
    run_lcase "$sh" "$fn" 1 yes yes 0 yes 0 0 0 "$c" || return 99
    chk "$(t [ "$(grep -c 'rec-save\|agent push\|tool ' "$T/calls")" = 0 ])" "L5 copy of the $c fails: no rec-save, no push, no tool"
    line "set=0 unread copy push=- commit=-" "L5 copy of the $c fails"
    l6 "copy of the $c fails"
  done
  # NWP-20261228-06: the texts' save. L8 the call kind 3, the sms kind 0: one push of an out/ holding both kinds.
  LSET="call.set call.del sms.set other.set notes mms.del/"; LSMS=ce
  run_lcase "$sh" "$fn" 1 yes yes 3 no 0 || return 99
  chk "$(t calls "agent rec-save call out holds call.del call.set sms.set ")" "L8 call 3, sms 0: out/ holds the restored call.set, call.del and sms.set when rec-save call starts"
  chk "$(t calls "agent rec-save sms s3 $T/pw.rbprof $T/pw.rbpass env set=$T/state/recsave/in rc=0 out=$T/state/recsave/out")" "L8 call 3, sms 0: rec-save sms gets the bare name, the restored set, its code and out/"
  chk "$(t calls "tool sms-rows")" "L8 call 3, sms 0: the tool reads the SMS rows"
  chk "$(t calls "staged db cedb")" "L8 call 3, sms 0: the copy is the CE text db"
  chk "$(t calls "staged wal cewal")" "L8 call 3, sms 0: the CE -wal is staged beside it"
  chk "$(t calls "agent rec-save sms stdin sms-row-fixture_end 1_")" "L8 call 3, sms 0: rec-save sms reads the tool's rows"
  chk "$(t [ "$(npush)" = 1 ])" "L8 call 3, sms 0: one push"
  chk "$(t calls "agent push files call.del call.set sms.set ")" "L8 call 3, sms 0: the push carries every restored kind and nothing else"
  chk "$(t calls "agent push file call.set=r-call.set")" "L8 call 3, sms 0: the push carries the restored call.set"
  chk "$(t calls "agent push file call.del=r-call.del")" "L8 call 3, sms 0: the push carries the restored call.del"
  chk "$(t calls "agent push file sms.set=newsms")" "L8 call 3, sms 0: the push carries rec-save sms's sms.set"
  chk "$(t [ "$(ncommit)" = 1 ])" "L8 call 3, sms 0: one commit"
  chk "$(t before "agent rec-save sms" "agent push s3")" "L8 call 3, sms 0: both writers, then the push"
  chk "$(t before "agent push s3" "agent rec-save commit")" "L8 call 3, sms 0: the push, then the commit"
  line "set=0 rc=3 push=0 commit=0" "L8 call 3, sms 0"
  sline "rc=0 db=ce" "L8 call 3, sms 0"
  l6 "call 3, sms 0"
  LSRC=3; LSOUT=no
  run_lcase "$sh" "$fn" 1 yes yes 3 no 0 || return 99
  chk "$(t [ "$(npush)" = 0 ])" "L9 both 3: no push"
  chk "$(t [ "$(ncommit)" = 0 ])" "L9 both 3: no commit"
  line "set=0 rc=3 push=- commit=-" "L9 both 3"
  sline "rc=3 db=ce" "L9 both 3"
  l6 "both 3"
  LSET="call.set sms.set"; LSRC=1
  run_lcase "$sh" "$fn" 1 yes yes 1 no 0 0 1 || return 99
  chk "$(t grep -qx "agent rec-save call out holds " "$T/calls")" "L10 restore 1: out/ holds nothing when rec-save call starts"
  chk "$(t grep -qx "agent rec-save sms out holds " "$T/calls")" "L10 restore 1: out/ holds nothing when rec-save sms starts"
  chk "$(t calls "env set=$T/state/recsave/in rc=1 ")" "L10 restore 1: the writers get NOWHERE_REC_SET_RC=1"
  chk "$(t [ "$(npush)" = 0 ])" "L10 restore 1: no push"
  chk "$(t [ "$(ncommit)" = 0 ])" "L10 restore 1: no commit"
  line "set=1 rc=1 push=- commit=-" "L10 restore 1"
  l6 "restore 1"
  lreset; LSET="call.set sms.set"; LSMS=de
  run_lcase "$sh" "$fn" 1 no yes 0 yes 0 || return 99
  chk "$(t calls "agent rec-save sms s3")" "L11 no call db: rec-save sms runs"
  chk "$(t calls "staged db dedb")" "L11 no call db, DE text db: the copy is the DE text db"
  chk "$(t calls "staged wal dewal")" "L11 no call db, DE text db: the DE -wal is staged beside it"
  chk "$(t [ "$(grep -c 'rec-save call\|calllog-rows' "$T/calls")" = 0 ])" "L11 no call db: no call rec-save, no call log read"
  chk "$(t [ "$(npush)" = 1 ])" "L11 no call db: one push"
  chk "$(t calls "agent push files call.set sms.set ")" "L11 no call db: the push carries the restored call.set and the new sms.set"
  chk "$(t [ "$(ncommit)" = 1 ])" "L11 no call db: one commit"
  line "set=0 unread no-db push=0 commit=0" "L11 no call db"
  sline "rc=0 db=de" "L11 no call db"
  l6 "no call db"
  lreset; LSMS=both
  run_lcase "$sh" "$fn" 1 yes yes 0 yes 0 0 0 sdb || return 99
  chk "$(t [ "$(grep -c 'rec-save sms\|sms-rows' "$T/calls")" = 0 ])" "L12 copy of the text db fails: no sms rec-save, no sms read"
  chk "$(t [ "$(npush)" = 1 ])" "L12 copy of the text db fails: the call kind still pushes"
  line "set=0 rc=0 push=0 commit=0" "L12 copy of the text db fails"
  sline "unread copy db=ce" "L12 copy of the text db fails"
  l6 "copy of the text db fails"
  # L13: the repair. A writer that fails removes its own files from out/; the restored bytes go back before the push.
  LSET="call.set call.del sms.set sms.del mms.set mms.del"; LSMS=ce; LCRM="call.set call.del"
  run_lcase "$sh" "$fn" 1 yes yes 1 no 0 || return 99
  chk "$(t [ "$(npush)" = 1 ])" "L13 call 1 removes its files, sms 0: one push"
  chk "$(t calls "agent push files call.del call.set mms.del mms.set sms.del sms.set ")" "L13 call 1 removes its files, sms 0: the push carries every kind"
  chk "$(t calls "agent push file call.set=r-call.set")" "L13 call 1 removes its files, sms 0: the push carries the restored call.set"
  chk "$(t calls "agent push file call.del=r-call.del")" "L13 call 1 removes its files, sms 0: the push carries the restored call.del"
  chk "$(t calls "agent push file sms.set=newsms")" "L13 call 1 removes its files, sms 0: the push carries rec-save sms's sms.set"
  chk "$(t [ "$(ncommit)" = 1 ])" "L13 call 1 removes its files, sms 0: one commit"
  line "set=0 rc=1 push=0 commit=0" "L13 call 1 removes its files, sms 0"
  l6 "call 1 removes its files"
  LCRM=""; LSRC=1; LSOUT=no; LSRM="sms.set sms.del mms.set mms.del"
  run_lcase "$sh" "$fn" 1 yes yes 0 yes 0 || return 99
  chk "$(t calls "agent push files call.del call.set mms.del mms.set sms.del sms.set ")" "L13 sms 1 removes its files, call 0: the push carries every kind"
  chk "$(t calls "agent push file sms.set=r-sms.set")" "L13 sms 1 removes its files, call 0: the push carries the restored sms.set"
  chk "$(t calls "agent push file mms.del=r-mms.del")" "L13 sms 1 removes its files, call 0: the push carries the restored mms.del"
  chk "$(t calls "agent push file call.set=newset")" "L13 sms 1 removes its files, call 0: the push carries rec-save call's call.set"
  sline "rc=1 db=ce" "L13 sms 1 removes its files, call 0"
  l6 "sms 1 removes its files"
  LSRC=0; LSOUT=yes; LSRM=""; LCRM="call.set"
  for c in repair through; do
    run_lcase "$sh" "$fn" 1 yes yes 1 no 0 0 0 "$c" || return 99
    chk "$(t [ "$(npush)" = 0 ])" "L13 the $c copy fails: no push"
    chk "$(t [ "$(ncommit)" = 0 ])" "L13 the $c copy fails: no commit"
    chk "$(t logged "[roamd] rec save: unread copy-through (user 10)")" "L13 the $c copy fails: roamd says unread copy-through"
    line "set=0 rc=1 push=- commit=-" "L13 the $c copy fails"
    l6 "the $c copy fails"
  done
  # L14: two saves in one session, the first push failing. The stub keeps each kind's pending base as the agent does
  # (dropped when its writer starts, made by an exit 0, moved to the base by the commit).
  lreset; LBETWEEN="rm -f \"\$T/$DBREL\" \"\$T/$DBREL-wal\"; printf cedb > \"\$T/data/user/10/$SMSREL\"; echo 0 > \"\$T/prc\""
  run_lcase "$sh" "$fn" 1 yes yes 0 yes 1 || return 99
  chk "$(t [ "$(npush)" = 2 ])" "L14 call 0 and the push fails, then no call db and sms 0: two pushes"
  chk "$(t [ "$(ncommit)" = 1 ])" "L14 call 0 and the push fails, then no call db and sms 0: one commit"
  chk "$(t calls "agent drop call pending s3 $T/pw.rbprof $T/pw.rbpass out=unset")" "L14 call 0 and the push fails, then no call db and sms 0: the skipped call writer runs on an empty stdin, with no out/"
  chk "$(t before "agent drop call pending" "agent rec-save commit")" "L14 call 0 and the push fails, then no call db and sms 0: the call writer drops its pending base before the commit"
  chk "$(t [ ! -e "$T/base-call" ])" "L14 call 0 and the push fails, then no call db and sms 0: the commit does not advance the unpublished call base"
  chk "$(t [ -e "$T/base-sms" ])" "L14 call 0 and the push fails, then no call db and sms 0: the commit advances the sms base"
  chk "$(t [ "$(grep '^\[roamd\] rec save call:' "$T/log" | tail -n 1)" = "[roamd] rec save call: set=0 unread no-db push=0 commit=0 (user 10)" ])" "L14 call 0 and the push fails, then no call db and sms 0: the second call line"
  l6 "two saves, call then sms"
  lreset; LSMS=ce
  LBETWEEN="rm -f \"\$T/data/user/10/$SMSREL\" \"\$T/data/user/10/$SMSREL-wal\"; echo 0 > \"\$T/src.call\"; echo 0 > \"\$T/prc\""
  run_lcase "$sh" "$fn" 1 yes yes 3 yes 1 || return 99
  chk "$(t [ "$(npush)" = 2 ])" "L14 sms 0 and the push fails, then no text db and call 0: two pushes"
  chk "$(t [ "$(ncommit)" = 1 ])" "L14 sms 0 and the push fails, then no text db and call 0: one commit"
  chk "$(t calls "agent drop sms pending s3 $T/pw.rbprof $T/pw.rbpass out=unset")" "L14 sms 0 and the push fails, then no text db and call 0: the skipped sms writer runs on an empty stdin, with no out/"
  chk "$(t [ ! -e "$T/base-sms" ])" "L14 sms 0 and the push fails, then no text db and call 0: the commit does not advance the unpublished sms base"
  chk "$(t [ -e "$T/base-call" ])" "L14 sms 0 and the push fails, then no text db and call 0: the commit advances the call base"
  chk "$(t [ "$(grep '^\[roamd\] rec save sms:' "$T/log" | tail -n 1)" = "[roamd] rec save sms: unread no-db db=none (user 10)" ])" "L14 sms 0 and the push fails, then no text db and call 0: the second sms line"
  l6 "two saves, sms then call"
  # NWP-20261229-04: the contacts' and the calendar's save. L15 call 3, sms 3, contact 0: one push of an out/ holding every
  # restored kind's files and the new contact.set; one commit, after the push.
  lreset; LSET="call.set call.del sms.set sms.del mms.set mms.del contact.set contact.del event.set event.del"
  LSMS=ce; LSRC=3; LSOUT=no; LCDB=yes; LCRC=0; LEDB=yes; LERC=3; LEOUT=no
  run_lcase "$sh" "$fn" 1 yes yes 3 no 0 || return 99
  chk "$(t calls "agent rec-save contact s3 $T/pw.rbprof $T/pw.rbpass env set=$T/state/recsave/in rc=0 out=$T/state/recsave/out")" "L15 call 3, sms 3, contact 0: rec-save contact gets the bare name, the restored set, its code and out/"
  chk "$(t calls "agent rec-save contact out holds call.del call.set contact.del contact.set event.del event.set mms.del mms.set sms.del sms.set ")" "L15 call 3, sms 3, contact 0: out/ holds every restored kind when rec-save contact starts"
  chk "$(t calls "tool contacts-rows")" "L15 call 3, sms 3, contact 0: the tool reads the contact rows"
  chk "$(t calls "staged db ctdb")" "L15 call 3, sms 3, contact 0: the copy is the CE contacts2.db"
  chk "$(t calls "staged wal ctwal")" "L15 call 3, sms 3, contact 0: the contacts -wal is staged beside it"
  chk "$(t calls "agent rec-save contact stdin contact-row-fixture_end 1 0_")" "L15 call 3, sms 3, contact 0: rec-save contact reads the tool's rows"
  chk "$(t calls "tool calendar-rows")" "L15 call 3, sms 3, contact 0: the tool reads the calendar rows"
  chk "$(t calls "staged db caldb")" "L15 call 3, sms 3, contact 0: the copy is the CE calendar.db"
  chk "$(t calls "staged wal calwal")" "L15 call 3, sms 3, contact 0: the calendar -wal is staged beside it"
  chk "$(t calls "agent rec-save event s3 $T/pw.rbprof $T/pw.rbpass env set=$T/state/recsave/in rc=0 out=$T/state/recsave/out")" "L15 call 3, sms 3, contact 0: rec-save event gets the bare name, the restored set, its code and out/"
  chk "$(t calls "agent rec-save event stdin event-row-fixture_end 1 0_")" "L15 call 3, sms 3, contact 0: rec-save event reads the tool's rows"
  chk "$(t before "agent rec-save sms" "agent rec-save contact")" "L15 call 3, sms 3, contact 0: the sms writer, then the contact writer"
  chk "$(t before "agent rec-save contact" "agent rec-save event")" "L15 call 3, sms 3, contact 0: the contact writer, then the event writer"
  chk "$(t before "agent rec-save event" "agent push s3")" "L15 call 3, sms 3, contact 0: the four writers, then the push"
  chk "$(t [ "$(npush)" = 1 ])" "L15 call 3, sms 3, contact 0: one push"
  chk "$(t calls "agent push files call.del call.set contact.del contact.set event.del event.set mms.del mms.set sms.del sms.set ")" "L15 call 3, sms 3, contact 0: the push carries every restored kind"
  chk "$(t calls "agent push file contact.set=newcontact")" "L15 call 3, sms 3, contact 0: the push carries rec-save contact's contact.set"
  chk "$(t calls "agent push file contact.del=r-contact.del")" "L15 call 3, sms 3, contact 0: the push carries the restored contact.del"
  chk "$(t calls "agent push file event.set=r-event.set")" "L15 call 3, sms 3, contact 0: the push carries the restored event.set"
  chk "$(t calls "agent push file call.set=r-call.set")" "L15 call 3, sms 3, contact 0: the push carries the restored call.set"
  chk "$(t calls "agent push file sms.del=r-sms.del")" "L15 call 3, sms 3, contact 0: the push carries the restored sms.del"
  chk "$(t [ "$(ncommit)" = 1 ])" "L15 call 3, sms 3, contact 0: one commit"
  chk "$(t before "agent push s3" "agent rec-save commit")" "L15 call 3, sms 3, contact 0: the push, then the commit"
  chk "$(t [ -e "$T/base-contact" ])" "L15 call 3, sms 3, contact 0: the commit advances the contact base"
  line "set=0 rc=3 push=0 commit=0" "L15 call 3, sms 3, contact 0"
  kline contact "rc=0" "L15 call 3, sms 3, contact 0"
  kline event "rc=3" "L15 call 3, sms 3, contact 0"
  l6 "call 3, sms 3, contact 0"
  # L16 the event kind alone: 0 publishes, 2 (usage: an agent without the kind) never does.
  LCRC=3; LCOUT=no; LERC=0; LEOUT=yes
  run_lcase "$sh" "$fn" 1 yes yes 3 no 0 || return 99
  chk "$(t [ "$(npush)" = 1 ])" "L16 event 0 alone: one push"
  chk "$(t calls "agent push file event.set=newevent")" "L16 event 0 alone: the push carries rec-save event's event.set"
  chk "$(t [ "$(ncommit)" = 1 ])" "L16 event 0 alone: one commit"
  kline event "rc=0" "L16 event 0 alone"
  l6 "event 0 alone"
  LERC=2; LEOUT=no
  run_lcase "$sh" "$fn" 1 yes yes 3 no 0 || return 99
  chk "$(t calls "agent rec-save event s3")" "L16 event 2 alone: rec-save event runs"
  chk "$(t [ "$(npush)" = 0 ])" "L16 event 2 alone: no push"
  chk "$(t [ "$(ncommit)" = 0 ])" "L16 event 2 alone: no commit"
  line "set=0 rc=3 push=- commit=-" "L16 event 2 alone"
  kline event "rc=2" "L16 event 2 alone"
  l6 "event 2 alone"
  LCRC=2
  run_lcase "$sh" "$fn" 1 yes yes 3 no 0 || return 99
  chk "$(t [ "$(npush)" = 0 ])" "L16 contact 2 and event 2: no push"
  kline contact "rc=2" "L16 contact 2 and event 2"
  l6 "contact 2 and event 2"
  # L17 a missing contacts2.db still runs the event writer: the contact writer runs on an empty stdin, with no out/.
  lreset; LSET="call.set contact.set"; LSRC=3; LSOUT=no; LCDB=no; LEDB=yes; LERC=0
  run_lcase "$sh" "$fn" 1 yes yes 3 no 0 || return 99
  chk "$(t calls "agent drop contact pending s3 $T/pw.rbprof $T/pw.rbpass out=unset")" "L17 no contacts db: the contact writer runs on an empty stdin, with no out/"
  chk "$(t [ "$(grep -c 'rec-save contact\|contacts-rows' "$T/calls")" = 0 ])" "L17 no contacts db: no contact rec-save, no contact read"
  chk "$(t calls "agent rec-save event s3 $T/pw.rbprof $T/pw.rbpass env set=$T/state/recsave/in rc=0 out=$T/state/recsave/out")" "L17 no contacts db: rec-save event runs"
  chk "$(t [ "$(npush)" = 1 ])" "L17 no contacts db: one push"
  chk "$(t calls "agent push files call.set contact.set event.set ")" "L17 no contacts db: the push carries the restored call.set and contact.set and the new event.set"
  chk "$(t [ "$(ncommit)" = 1 ])" "L17 no contacts db: one commit"
  kline contact "unread no-db" "L17 no contacts db"
  kline event "rc=0" "L17 no contacts db"
  l6 "no contacts db"
  lreset; LCDB=yes; LEDB=yes
  run_lcase "$sh" "$fn" 1 yes no 0 yes 0 || return 99
  chk "$(t calls "agent drop contact pending s3 $T/pw.rbprof $T/pw.rbpass out=unset")" "L17 no tool: the contact writer runs on an empty stdin, with no out/"
  chk "$(t calls "agent drop event pending s3 $T/pw.rbprof $T/pw.rbpass out=unset")" "L17 no tool: the event writer runs on an empty stdin, with no out/"
  kline contact "unread no-tool" "L17 no tool"
  kline event "unread no-tool" "L17 no tool"
  l6 "no tool, contacts and calendar"
  for c in cdb edb; do
    run_lcase "$sh" "$fn" 1 yes yes 3 no 0 0 0 "$c" || return 99
    if [ "$c" = cdb ]; then
      chk "$(t calls "agent drop contact pending s3 $T/pw.rbprof $T/pw.rbpass out=unset")" "L17 copy of the contacts db fails: the contact writer runs on an empty stdin, with no out/"
      chk "$(t [ "$(grep -c 'contacts-rows' "$T/calls")" = 0 ])" "L17 copy of the contacts db fails: no contact read"
      chk "$(t calls "agent rec-save event s3")" "L17 copy of the contacts db fails: rec-save event runs"
      kline contact "unread copy" "L17 copy of the contacts db fails"; kline event "rc=0" "L17 copy of the contacts db fails"
    else
      chk "$(t calls "agent drop event pending s3 $T/pw.rbprof $T/pw.rbpass out=unset")" "L17 copy of the calendar db fails: the event writer runs on an empty stdin, with no out/"
      chk "$(t [ "$(grep -c 'calendar-rows' "$T/calls")" = 0 ])" "L17 copy of the calendar db fails: no calendar read"
      chk "$(t calls "agent rec-save contact s3")" "L17 copy of the calendar db fails: rec-save contact runs"
      kline contact "rc=0" "L17 copy of the calendar db fails"; kline event "unread copy" "L17 copy of the calendar db fails"
    fi
    chk "$(t [ "$(npush)" = 1 ])" "L17 copy of the $c fails: the other kind still pushes"
    l6 "copy of the $c fails"
  done
  # L18 the repair runs after all four writers: the contact writer fails and removes its files, the event writer
  # writes; the push carries the restored contact bytes.
  lreset; LSET="call.set contact.set contact.del event.set"; LSRC=3; LSOUT=no; LCDB=yes; LCRC=1; LCOUT=no
  LKRM="contact.set contact.del"; LEDB=yes; LERC=0
  run_lcase "$sh" "$fn" 1 yes yes 3 no 0 || return 99
  chk "$(t [ "$(npush)" = 1 ])" "L18 contact 1 removes its files, event 0: one push"
  chk "$(t calls "agent push files call.set contact.del contact.set event.set ")" "L18 contact 1 removes its files, event 0: the push carries every kind"
  chk "$(t calls "agent push file contact.set=r-contact.set")" "L18 contact 1 removes its files, event 0: the push carries the restored contact.set"
  chk "$(t calls "agent push file contact.del=r-contact.del")" "L18 contact 1 removes its files, event 0: the push carries the restored contact.del"
  chk "$(t calls "agent push file event.set=newevent")" "L18 contact 1 removes its files, event 0: the push carries rec-save event's event.set"
  kline contact "rc=1" "L18 contact 1 removes its files, event 0"
  l6 "contact 1 removes its files"
  # L19 the push fails: no commit. Then two saves, the first push failing with contact 0; the second skips the contacts
  # (no db) and pushes the calendar: the commit never advances the unpublished contact base.
  lreset; LCDB=yes; LCRC=0; LEDB=yes; LERC=3; LEOUT=no
  run_lcase "$sh" "$fn" 1 yes yes 3 no 4 || return 99
  chk "$(t calls "agent push s3")" "L19 contact 0, the push fails: the push ran"
  chk "$(t [ "$(ncommit)" = 0 ])" "L19 contact 0, the push fails: no commit"
  line "set=0 rc=3 push=4 commit=-" "L19 contact 0, the push fails"
  l6 "contact 0, the push fails"
  LERC=0; LEOUT=yes
  LBETWEEN="rm -f \"\$T/data/user/10/$CTREL\" \"\$T/data/user/10/$CTREL-wal\"; echo 0 > \"\$T/prc\""
  run_lcase "$sh" "$fn" 1 yes yes 3 no 1 || return 99
  chk "$(t [ "$(npush)" = 2 ])" "L19 contact 0 and the push fails, then no contacts db and event 0: two pushes"
  chk "$(t [ "$(ncommit)" = 1 ])" "L19 contact 0 and the push fails, then no contacts db and event 0: one commit"
  chk "$(t [ ! -e "$T/base-contact" ])" "L19 contact 0 and the push fails, then no contacts db and event 0: the commit does not advance the unpublished contact base"
  chk "$(t [ -e "$T/base-event" ])" "L19 contact 0 and the push fails, then no contacts db and event 0: the commit advances the event base"
  l6 "two saves, contact then event"
  lreset
  return "$n"
}

# L7: the call site in `out`, statically: on the line after the `_ce_end=` line, which is the line after
# `_push vault "$name" "$USERDIR"`; guarded by `$stopped`; once; in the foreground. l7 <roamd file>: prints ok or why.
l7() {
  awk '
    $0 == "    _push vault \"$name\" \"$USERDIR\"" { s = 1; next }
    s == 1 { s = ($0 ~ /^    _ce_end=""; \[ "\$stopped" = 0 \] && _ce_end=\$\(_ms\)/) ? 2 : 0; next }
    s == 2 { if ($0 ~ /^    if \[ "\$stopped" = 0 \]; then rec_save_call "\$uid"; fi( +#.*)?$/) ok = 1; s = 0 }
    /^[^#]*rec_save_call "\$uid"/ { n++ }
    END { if (ok && n == 1) print "ok"; else print "site " ok + 0 " calls " n + 0 }
  ' "$1"
}

for SH in "${SHELLS[@]}"; do
  cases "$SH" "$FN" ""; f=$?
  TOTAL=$((TOTAL + f))
  scases "$SH" "$FNS" ""; f=$?
  TOTAL=$((TOTAL + f))
  ccases "$SH" "$FNC" ""; f=$?
  TOTAL=$((TOTAL + f))
  gcases "$SH" "$FN" "$FNS" "$REG" ""; f=$?
  TOTAL=$((TOTAL + f))
  lcases "$SH" "$FNL" ""; f=$?
  TOTAL=$((TOTAL + f))
  ecases "$SH" "$FNE" ""; f=$?
  TOTAL=$((TOTAL + f))
done
L7=$(l7 "$ROAMD")
if [ "$L7" = ok ]; then
  echo "  ok    L7 the call site: once, on the line after the _ce_end= line that follows _push vault, guarded by \$stopped, in the foreground"
else echo "  FAIL  L7 the call site ($L7)"; TOTAL=$((TOTAL + 1)); fi

# R5, S6, H4 and I4: the call sites, statically. rec_base_call on the line after the mms-remap block's `fi`,
# rec_base_sms on the line after it (NWP-20261224-04), then the `fi` of `if [ -z "$_innet" ]`; each once, each in the
# foreground. NWP-20261225-06: between rec_base_sms and that `fi` the check accepts only `rec_base_contact "$uid"` and
# `rec_base_event "$uid"` lines (slice 5's two halves), each once; H4 needs rec_base_contact there.
# NWP-20261225-08: I4 needs rec_base_event there too, after rec_base_sms with at most a rec_base_contact line between.
SITE=$(awk '
  $0 == "          unset _mmsrc" { s = 1; next }
  s == 1 { if ($0 == "        fi") { s = 2; next } else { s = 0 } }
  s == 2 { if ($0 ~ /^        rec_base_call "\$uid"( +#.*)?$/) { s = 3; next } else { s = 0 } }
  s == 3 { if ($0 ~ /^        rec_base_sms "\$uid"( +#.*)?$/) { s = 4; split("", seen); next } else { s = 0 } }
  s == 4 {
    if ($0 == "      fi") { print "ok" (seen["contact"] == 1 ? " contact" : "") (seen["event"] == 1 ? " event" : ""); s = 0; next }
    if ($0 ~ /^        rec_base_(contact|event) "\$uid"( +#.*)?$/) {
      k = $0; sub(/^        rec_base_/, "", k); sub(/ .*/, "", k)
      if (seen[k]++) s = 0
      next
    }
    s = 0
  }
' "$ROAMD")
NCALL=$(grep -cE '^[[:space:]]*rec_base_call "\$uid"' "$ROAMD")
NSMS=$(grep -cE '^[[:space:]]*rec_base_sms "\$uid"' "$ROAMD")
NCONTACT=$(grep -cE '^[[:space:]]*rec_base_contact "\$uid"' "$ROAMD")
NEVENT=$(grep -cE '^[[:space:]]*rec_base_event "\$uid"' "$ROAMD")
# I4 (NWP-20261225-08): rec_base_event after rec_base_sms, with at most a rec_base_contact line between, in the foreground
EVSITE=$(awk '
  $0 ~ /^        rec_base_sms "\$uid"( +#.*)?$/ { s = 1; next }
  s == 1 && $0 ~ /^        rec_base_contact "\$uid"( +#.*)?$/ { next }
  s == 1 { if ($0 ~ /^        rec_base_event "\$uid"( +#.*)?$/) { print "ok" } s = 0 }
' "$ROAMD")
INNET=$(awk '/^      if \[ -z "\$_innet" \]; then .*MMS remap/ {f=1} f && /^        rec_base_call "\$uid"/ {print "in"; exit} f && /^      fi$/ {exit}' "$ROAMD")
if [ "$SITE" = "ok contact event" ] && [ "$NCALL" = 1 ] && [ "$NSMS" = 1 ] && [ "$NCONTACT" = 1 ] && [ "$INNET" = in ]; then
  echo "  ok    R5/S6/H4 the call sites: once each, rec_base_call after the mms-remap fi, rec_base_sms on the next line, rec_base_contact after it before the fi, inside if [ -z \"\$_innet\" ], in the foreground"
else echo "  FAIL  R5/S6/H4 the call sites (call, sms, contact, fi '$SITE', calls $NCALL, sms calls $NSMS, contact calls $NCONTACT, in-innet '$INNET')"; TOTAL=$((TOTAL + 1)); fi
if [ "$EVSITE" = ok ] && [ "$NEVENT" = 1 ] && [ "$SITE" = "ok contact event" ]; then
  echo "  ok    I4 the call site: rec_base_event once, after rec_base_sms in its block, before the fi, in the foreground"
else echo "  FAIL  I4 the call site (after sms '$EVSITE', event calls $NEVENT, fi '$SITE')"; TOTAL=$((TOTAL + 1)); fi

if [ "$TOTAL" -gt 0 ]; then echo "FAILED: $TOTAL roamd check(s)"; exit 1; fi
echo "== roamd: all cases pass"
[ "$MUTATE" = 1 ] || exit 0

# ---------------------------------------------------------------------------------------------------- mutants
fails=0
# NWP-20270107-36: MUTJOBS=<n> (default 2) judges n mutants at once through ci/mutjobs.sh. The serial
# pass passed the affected CI's 3 h step limit (run 95f247) with four mutants left. Each Go mutant has its own overlay
# and each roamd mutant its own function file, every case its own mktemp root, and no mutant writes to the package. The
# parent builds the mutants in order and the verdicts print in that order.
MUTJOBS="${MUTJOBS:-2}"   # 2 judges fit a 15 GB host; 6 at once stalled one on memory
. ../../ci/mutjobs.sh || exit 2
mj_init "$W/judge" || exit 2
gojudge() { # gojudge <label> <want test> <overlay>: one Go mutant's verdict; 0 only for a conviction
  local label="$1" want="$2" ov="$3" out rc
  if ! out=$(go vet -overlay "$ov" . 2>&1); then
    echo "  NOCOMPILE $label"; head -5 <<<"$out"; return 1
  fi
  out=$(go test -count=1 -timeout "$GO_TIMEOUT" -overlay "$ov" -run "$RUN_RE" . 2>&1); rc=$?
  if timed_out "$rc" "$out"; then   # before score_mutant: an earlier test's --- FAIL line is no conviction here
    echo "  TIMED-OUT $label -- go test ran past $GO_TIMEOUT: a loaded host, or a mutant that hangs"
    tail -n 15 <<<"$out"
    return 1
  fi
  score_mutant "$label" "$rc" "$out" || return 1
  if [[ "$out" != *"--- FAIL: $want "* ]]; then
    echo "  WRONG-TEST $label -- $want did not fail"; return 1
  fi
}
mut() { # mut <label> <want test> <file> <old> <new> ...: replaces the FIRST exact match of each old in file
  local label="$1" want="$2" src="$3" m ov
  shift 3
  m=$(mktemp -p "$W" mut.XXXX.go) && ov=$(mktemp -p "$W" ov.XXXX.json) || { mj_now "  INERT     $label -- no temp file" 1; return; }
  python3 -I - "$src" "$m" "$@" <<'PY' || { mj_now "  INERT     $label -- the mutation did not apply" 1; return; }
import sys
src, dst, pairs = sys.argv[1], sys.argv[2], sys.argv[3:]
s = open(src).read()
for k in range(0, len(pairs), 2):
    old, new = pairs[k], pairs[k + 1]
    if old not in s:
        sys.exit(1)
    s = s.replace(old, new, 1)
open(dst, 'w').write(s)
PY
  printf '{"Replace":{"%s":"%s"}}\n' "$PWD/$src" "$m" >"$ov"
  mj_run "$label" gojudge "$label" "$want" "$ov"
}
# NWP-20270108-33: the TIMED-OUT verdict is checked here, in the parent, before any mutant runs.
self_check() {
  local out rc ov="$W/self-check.json"
  sc_fail() { echo "SELF-CHECK FAILED: $1"; exit 1; }
  printf '{"Replace":{}}\n' >"$ov" || sc_fail "no overlay file"
  out=$(GO_TIMEOUT=1ms gojudge "self-check" TestRecBaseIdentity "$ov"); rc=$?
  if [ "$rc" -ne 1 ] || [[ "$out" != "  TIMED-OUT "* ]]; then
    printf '%s\n' "$out"; sc_fail "a go test run past 1ms is not TIMED-OUT with status 1 (status $rc)"
  fi
  if timed_out 0 "panic: test timed out after 1ms"; then sc_fail "timed_out is true for a run that ended with rc 0"; fi
  if timed_out 1 "log: panic: test timed out after 1ms"; then sc_fail "timed_out is true for the words in the middle of a line"; fi
  if timed_out 1 "signal: killed"; then sc_fail "timed_out is true for a killed run"; fi
  echo "self-check: a run past its limit is TIMED-OUT; rc 0, the words inside a line and a killed run are not"
}
self_check
mut "B1 the merge key not from the DK" TestRecBaseIdentity rec_base.go \
  'hkdf.New(sha256.New, dk, nil, []byte("nowhere-merge-id-v1"))' 'hkdf.New(sha256.New, []byte("constant"), nil, []byte("nowhere-merge-id-v1"))'
mut "B2 no length framing (the class byte kept)" TestRecBaseIdentity rec_base.go \
  $'\tdst = binary.AppendUvarint(dst, uint64(len(f.b)))\n' $'\t_ = binary.AppendUvarint\n'
mut "B3 the flags in the id" TestRecBaseIdentity rec_base.go \
  'range []recField{r.number, r.date, r.duration, r.typ}' 'range []recField{r.number, r.date, r.duration, r.typ, r.isNew, r.isRead}'
mut "B4 written with the flag off" TestRecBaseOff rec_base.go \
  $'func recBaseRun(args []string, in io.Reader, out io.Writer) int {\n\tif convergeDir() == "" {' \
  $'func recBaseRun(args []string, in io.Reader, out io.Writer) int {\n\tif false {' \
  $'func recBaseFile(bare, pass, kind string) string {\n\td := convergeDir()' \
  $'func recBaseFile(bare, pass, kind string) string {\n\td := filepath.Join(os.Getenv("NOWHERE_STATE"), "converge")'
mut "B5 the end count not checked" TestRecBaseStrict rec_base.go \
  'if err != nil || want != len(lines)-1 {' 'if err != nil {'
mut "B6 a parse failure keeps the old table" TestRecBaseStrict rec_base.go \
  $'\tos.Remove(f) // no base until this read has passed: a failure below leaves none\n' '' \
  $'\t\tos.Remove(f)\n\t\tfmt.Fprintf(out, "rec base call: unread %s\\n", why)' $'\t\tfmt.Fprintf(out, "rec base call: unread %s\\n", why)'
mut "B7 the number in the stdout line" TestRecBaseNoNames rec_base.go \
  'fmt.Fprintf(out, "rec base call: rows=%d dup=%d field_bytes=%d table_bytes=%d\n", len(rows), dup, fb, st.Size())' \
  'fmt.Fprintf(out, "rec base call: rows=%d dup=%d field_bytes=%d table_bytes=%d last=%x\n", len(rows), dup, fb, st.Size(), func() []byte { if len(rows) > 0 { return rows[len(rows)-1].number.b }; return nil }())'
mut "B10 an empty stdin reads parse (NWP-20261218-05)" TestRecBaseEmpty rec_base.go \
  'return unread("empty")' 'return unread("parse")'
# NWP-20261223-01: rec_call.go, the `#rec` call record set and the merge-in plan
mut "C1 another version read (rec_call)" TestRecSetDecode/version rec_call.go \
  'if n <= 0 || v != recSetVersion {' 'if _ = v; n <= 0 {'
mut "C2 the id not re-derived (rec_call)" TestRecSetDecode/identity rec_call.go \
  'if !bytes.Equal(callID(mk, row), id) {' 'if false {'
mut "C3 the count bound gone (rec_call)" TestRecSetDecode/count rec_call.go \
  $'\tif cnt > room {\n\t\treturn nil, errRecSetCount\n\t}\n' ''
mut "C4 INSERT ignores the live rows (rec_call)" TestRecPlanCall/live_and_remote rec_call.go \
  'if _, held := byID[id]; held {' 'if false {'
mut "C5 INSERT ignores deleted (rec_call)" TestRecPlanCall/deleted_remote rec_call.go \
  $'\t\tif deleted[id] {\n\t\t\tcontinue\n\t\t}\n\t\tp.Insert' $'\t\tp.Insert'
mut "C6 the flag OR made AND (rec_call)" TestRecPlanCall/remote_read rec_call.go \
  'if recPlanFlagSet(a) || recPlanFlagSet(b) {' 'if recPlanFlagSet(a) && recPlanFlagSet(b) {'
mut "C7 the encoder does not sort (rec_call)" TestRecSetEncode/golden rec_call.go \
  $'\ts := append([]recSetCall(nil), recs...)\n\trecSetSort(s)\n' $'\ts := append([]recSetCall(nil), recs...)\n'
# NWP-20261223-02: the deletion record (rec_del.go).
mut "E1 the merge keeps the later t" TestRecDelMerge rec_del.go \
  'if old, seen := at[e.ID]; !seen || e.T < old {' 'if old, seen := at[e.ID]; !seen || e.T > old {'
mut "E2 the prune boundary one day later" TestRecDelAge rec_del.go \
  'recDelKeepMin  = 90 * 24 * 60' 'recDelKeepMin  = 91 * 24 * 60'
mut "E3 the count bound 201" TestRecDelBound rec_del.go \
  'recDelMaxCount = 200 ' 'recDelMaxCount = 201 '
mut "E4 no quarter bound" TestRecDelBound rec_del.go \
  'if len(add) > recDelMaxCount || 4*len(add) > len(base.IDs) {' 'if len(add) > recDelMaxCount {'
mut "E5 no doubt check" TestRecDelDetect rec_del.go \
  'if !liveOK || !receiptOK || !recDelBaseKindOK(base) {' \
  'if !recDelBaseKindOK(base) {'
mut "E6 version 2 accepted" TestRecDelDecode rec_del.go \
  'if w.V != 1 {' 'if w.V != 1 && w.V != 2 {'
mut "E7 an identity in the line" TestRecDelLine rec_del.go \
  '"rec del %s: %s would=%d base=%d"' '"rec del %s: %s would=%d base=%d id=0123456789abcdef0123456789abcdef"'
mut "E8 a decoder that stops at the first value" TestRecDelDecode rec_del.go \
  'import (
	"encoding/json"' 'import (
	"bytes"
	"encoding/json"' \
  'if err := json.Unmarshal(b, &w); err != nil {' 'if d := json.NewDecoder(bytes.NewReader(b)); d.Decode(&w) != nil || d.More() {'
# NWP-20261224-02: the SMS and MMS identities and base tables (rec_sms.go); F7 rec_base.go's kind check.
mut "F1 date_sent left out of the SMS id" TestRecSmsIdentity rec_sms.go \
  'range []recField{r.typ, r.address, r.date, r.dateSent, r.body}' 'range []recField{r.typ, r.address, r.date, r.body}'
mut "F2 msg_box left out of the m_id branch" TestRecSmsIdentity rec_sms.go \
  'range []recField{r.mID, r.msgBox}' 'range []recField{r.mID}'
mut "F3 the fallback for every MMS" TestRecSmsFallback rec_sms.go \
  $'\tif recMmsHasID(r) {\n' $'\tif false {\n'
mut "F4 the end count not checked (rec_sms)" TestRecSmsStrict rec_sms.go \
  'if err != nil || want != len(lines)-1 {' 'if _ = want; err != nil {'
F5=($'\tos.Remove(fs) // no base until this read has passed: a failure below leaves neither table\n\tos.Remove(fm)\n' '' \
  $'\t\tos.Remove(fs) // both, again: a failed second write must not leave the first table\n\t\tos.Remove(fm)\n' '')
mut "F5 a failure keeps the old tables" TestRecSmsStrict rec_sms.go "${F5[@]}"
mut "F5 a failure keeps the old tables (empty)" TestRecSmsEmpty rec_sms.go "${F5[@]}"
mut "F6 a body in the stdout line" TestRecSmsNoNames rec_sms.go \
  'fmt.Fprintf(out, "rec base sms: %s\nrec base mms: %s\n", sl, ml)' \
  'fmt.Fprintf(out, "rec base sms: %s body=%s\nrec base mms: %s\n", sl, func() string { if len(sms) > 0 { return string(sms[0].body.b) }; return "" }(), ml)'
mut "F7 the kind sms refused" TestRecSmsRun rec_base.go \
  '(args[3] != "call" && args[3] != "sms" && args[3] != "contact" && args[3] != "event")' '(args[3] != "call" && args[3] != "contact" && args[3] != "event")'
# NWP-20261225-03: rec_wire.go
mut "P1 the remote deletion set not passed to the plan" TestRecWireSignin rec_wire.go \
  'p := recPlanCall(recWireLive(mk, rows), set.Calls, remoteDel)' 'p := recPlanCall(recWireLive(mk, rows), set.Calls, nil)'
mut "P2 the plan written with NOWHERE_REC_SET_RC non-zero" TestRecWireGates rec_wire.go \
  'if os.Getenv("NOWHERE_REC_SET_RC") != "0" {' 'if false {'
mut "P3 REC-PLAN-DONE adds the ids when failed > 0" TestRecWireDaemon rec_wire.go \
  'if failed == 0 {' 'if failed < 1000000000 {'
mut "P4 the candidates merged on bound" TestRecWireBound rec_wire.go \
  'if verdict == "ok" {' 'if verdict != "doubt" {'
mut "P5 the remote set ignored at save" TestRecWireSave rec_wire.go \
  'p := recPlanCall(live, set.Calls, recWireDelIDs(del))' 'p := recPlanCall(live, nil, recWireDelIDs(del))'
mut "P6 the base written directly instead of .next" TestRecWireCommit rec_wire.go \
  'convergeWrite(next, nt)' 'convergeWrite(f, nt)'
mut "P7 a number in the plan line" TestRecWireNoNames rec_wire.go \
  'skip=%d\n", nIns, nDel, nFlg, p.Dup, skip)' 'skip=%d %s\n", nIns, nDel, nFlg, p.Dup, skip, ops.String())'
mut "P8 the daemon verbs read through recBaseFile" TestRecWireDaemon rec_wire.go \
  'plan := recWireFile(name, pass, "callplan")' 'plan := recBaseFile(name, pass, "callplan")' \
  'plan := recWireFile(name, pass, "callplan")' 'plan := recBaseFile(name, pass, "callplan")'
mut "P9 rec-save resolves the DK through the store" TestRecWireLocalOnly rec_wire.go \
  'mk, err := os.ReadFile(keyF)' 'mk, err := mergeKey(recBaseResolveDK("s3", bare, pass)), error(nil)'
# NWP-20261228-05: the texts' save (rec_text_save.go) and the commit of every kind (rec_wire.go).
mut "W5 rec-save sms removes another kind's file" TestRecTextSave rec_text_save.go \
  'nts, _ := recSmsBuildBase(mk, sms)' $'os.Remove(filepath.Join(outDir, "call.set"))\n\tnts, _ := recSmsBuildBase(mk, sms)'
mut "W6 deletion detection skipped for mms" TestRecTextSave rec_text_save.go \
  'recTextDetect(out, "mms", tm, idsM, receipt, set.MmsDel, now)' 'recTextDetect(out, "mms", tm, idsM, false, set.MmsDel, now)'
mut "W7 the commit advances only the call" TestRecTextSaveCommit rec_wire.go \
  $'rc := recSaveCommit(out, f, recBaseFile(bare, pass, "sms"), recBaseFile(bare, pass, "mms"),\n\t\t\trecBaseFile(bare, pass, "contact"), recBaseFile(bare, pass, "event"))' \
  'rc := recSaveCommit(out, f)'
mut "W8 a body in a line" TestRecTextSaveNoNames rec_text_save.go \
  'fmt.Fprintf(out, "rec save sms: out=%d' $'fmt.Fprintf(out, "body=%s ", sms[0].body.b)\n\tfmt.Fprintf(out, "rec save sms: out=%d'
# NWP-20261229-03: the records' save (rec_record_save.go) and the commit of the contact and event bases (rec_wire.go).
mut "Q7 the record verdict called with the live table as base" TestRecRecordSave rec_record_save.go \
  'k.verdict(tb, fd.live, fd.remote, recWireDelIDs(del))' 'k.verdict(fd.live, fd.live, fd.remote, recWireDelIDs(del))'
mut "Q8 an r id published from the live row" TestRecRecordSave rec_record_save.go \
  $'\t\t\t\t} else {\n\t\t\t\t\trecs = append(recs, remote[id])' $'\t\t\t\t} else {\n\t\t\t\t\trecs = append(recs, local[id])'
mut "Q9 the merged deletions not passed to the verdict" TestRecRecordSave rec_record_save.go \
  'k.verdict(tb, fd.live, fd.remote, recWireDelIDs(del))' 'k.verdict(tb, fd.live, fd.remote, nil)'
mut "Q10 rec-save contact or event removes another kind's file" TestRecRecordSave rec_record_save.go \
  'if !recRecordPublish(outDir, files, enc,' $'os.Remove(filepath.Join(outDir, "call.set"))\n\tif !recRecordPublish(outDir, files, enc,'
mut "Q11 the commit skips event" TestRecRecordSaveCommit rec_wire.go \
  'recBaseFile(bare, pass, "contact"), recBaseFile(bare, pass, "event"))' 'recBaseFile(bare, pass, "contact"))'
mut "Q12 a record field in a line" TestRecRecordSaveNoNames rec_record_save.go \
  'fmt.Fprintf(out, "rec save %s: out=%d' $'fmt.Fprintf(out, "row=%v ", rows)\n\tfmt.Fprintf(out, "rec save %s: out=%d'
# NWP-20261225-06: the contacts identity and base table (rec_contact.go).
mut "D1 the nid left out of the contact id" TestRecContactIdentity rec_contact.go \
  "m.Write(recFrame([]byte(\"contact\"), recField{class: 'v', b: nid}))" 'm.Write([]byte("contact"))'
mut "D2 + rows put in the table" TestRecContactLeftOut rec_contact.go \
  $'\t\tcase r.nid == "+":\n\t\t\tc.multi++\n\t\t\tcontinue\n' '' \
  'nid, err := hex.DecodeString(r.nid)' 'nid, err := hex.DecodeString(strings.Replace(r.nid, "+", "2b", 1))'
mut "D3 deleted rows kept" TestRecContactLeftOut rec_contact.go \
  'case r.deleted != "0":' 'case false:'
mut "D4 the end count not checked (rec_contact)" TestRecContactStrict rec_contact.go \
  'if !ok || want != int64(len(rows)) {' 'if _ = want; !ok {'
D5=($'\tos.Remove(f) // no base until this read has passed: a failure below leaves none\n' '' \
  $'\t\tos.Remove(f)\n\t\tfmt.Fprintf(out, "rec base contact: unread %s\\n", why)' $'\t\tfmt.Fprintf(out, "rec base contact: unread %s\\n", why)')
mut "D5 a failed parse keeps the old contact table" TestRecContactStrict rec_contact.go "${D5[@]}"
mut "D5 a failed parse keeps the old contact table (empty)" TestRecContactEmpty rec_contact.go "${D5[@]}"
mut "D6 an id in the contact line" TestRecContactNoNames rec_contact.go \
  'fmt.Fprintf(out, "rec base contact: %s\n", l)' \
  'fmt.Fprintf(out, "rec base contact: %s last=%s\n", l, func() string { for k := range t.IDs { return k }; return "" }())'
# NWP-20261227-03: the contact digest, the v 2 table and the contact verdict (rec_contact.go, rec_verdict.go).
mut "M1 the version hashed into the contact digest" TestRecContactDigestStable rec_contact.go \
  'b := append([]byte("contactrec"), id...)' 'b := append([]byte("contactrec"+r.version), id...)'
mut "M2 the d lines left out of the contact digest" TestRecContactDigestStable rec_contact.go \
  'for _, d := range r.data {' 'for _, d := range r.data[:0] {'
mut "M3 a stray d line accepted" TestRecContactParseD rec_contact.go \
  $'\t\t\tif len(rows) == 0 { // a d line before any c line belongs to no contact\n\t\t\t\treturn nil, 0, false\n' \
  $'\t\t\tif len(rows) == 0 { // a d line before any c line belongs to no contact\n\t\t\t\tcontinue\n'
mut "M4 the contact table written as v 1" TestRecContactBaseV2 rec_contact.go \
  't := recBaseTable{V: 2, Kind: "contact",' 't := recBaseTable{V: 1, Kind: "contact",'
mut "M5 recContactVerdict accepts a v 1 table" TestRecContactVerdict rec_verdict.go \
  'if t.V != 2 || t.Kind != "contact" {' 'if t.V < 1 || t.Kind != "contact" {'
# NWP-20261225-08: the calendar's identity and base table (rec_event.go).
mut "N1 the uid left out of the id" TestRecEventIdentity rec_event.go \
  'return recSmsMac(mk, recFrame([]byte("event"), r.uid))' 'return recSmsMac(mk, []byte("event"))'
mut "N2 the attendees left out of the digest" TestRecEventEdits rec_event.go \
  $'\tb = recFrame(b, recField{class: \'v\', b: r.attendees})\n' ''
mut "N3 deleted events kept" TestRecEventLeftOut rec_event.go \
  'if recEventIsDeleted(r) {' 'if false {'
mut "N4 the end count not checked (rec_event)" TestRecEventStrict rec_event.go \
  'if err != nil || want != len(lines)-1 {' 'if _ = want; err != nil {'
N5=($'\tos.Remove(fe) // no base until this read has passed: a failure below leaves none\n' '' \
  $'\t\tos.Remove(fe)\n\t\tfmt.Fprintf(out, "rec base event: unread %s\\n", why)' $'\t\tfmt.Fprintf(out, "rec base event: unread %s\\n", why)')
mut "N5 a failed parse keeps the old table" TestRecEventStrict rec_event.go "${N5[@]}"
mut "N5 a failed parse keeps the old table (empty)" TestRecEventEmpty rec_event.go "${N5[@]}"
mut "N6 a title in the stdout line" TestRecEventNoNames rec_event.go \
  'fmt.Fprintf(out, "rec base event: %s\n", l)' \
  'fmt.Fprintf(out, "rec base event: %s title=%s\n", l, func() string { if len(kept) > 0 { return string(kept[0].fields[0].b) }; return "" }())'
# NWP-20261228-09: the mint gate (rec_mint.go) and its contact marker (rec_contact.go).
mut "W11 a mint marker under measure" TestRecMintMarker rec_mint.go \
  'if !recOn() {' 'if convergeMode() == cvOff {'
mut "W12 the contact mint marker kept after a failed read" TestRecMintMarker rec_contact.go \
  $'\trecMintClear(bare, pass, "mintc")\n' ''
mut "W13 GET-REC-MINT answers without checking the caller" TestRecMintVerb rec_mint.go \
  'name, pass, ok := skipNoticeSession(conn, dest)' $'name, pass, _ := readRoamSession(dest)\n\tok := true'
mut "W14 the mint kinds' words swapped" TestRecMintVerb rec_mint.go \
  '{{"mintc", "contact"}, {"minte", "event"}}' '{{"mintc", "event"}, {"minte", "contact"}}'
# NWP-20261226-03: the texts' merge-in plans (rec_text_plan.go) and the deletion record's text kinds (rec_del.go).
mut "T1 a deleted remote text inserted" TestRecTextPlanDeleted rec_text_plan.go \
  'if _, held := byID[id]; held || deleted[id] {' 'if _, held := byID[id]; held {'
mut "T2 seen not ORed" TestRecTextPlanFlags rec_text_plan.go \
  'recPlanOr(a[1], b[1])' 'a[1]'
mut "T3 locked not ORed" TestRecTextPlanFlags rec_text_plan.go \
  'recPlanOr(a[2], b[2])' 'a[2]'
mut "T4 a media MMS left out of Insert" TestRecTextPlanMms rec_text_plan.go \
  'return recTextPlan(recTextMms, live, remote, deleted)' \
  'p := recTextPlan(recTextMms, live, remote, deleted); var keep []recSetMms; for _, r := range p.Insert { if r.Row.media == 0 { keep = append(keep, r) } }; p.Insert, p.Ins = keep, len(keep); return p'
mut "T5 the inserted MMS media count zeroed" TestRecTextPlanMms rec_text_plan.go \
  'return recTextPlan(recTextMms, live, remote, deleted)' \
  'p := recTextPlan(recTextMms, live, remote, deleted); for i := range p.Insert { p.Insert[i].Row.media = 0 }; return p'
mut "T6 two live rows of one id both kept in Out" TestRecTextPlanDup rec_text_plan.go \
  'p.Out = append(p.Out, recTextSet[R]{ID: id, Row: row})' \
  'for range ls { p.Out = append(p.Out, recTextSet[R]{ID: id, Row: row}) }'
mut "T7 recDelDecode refuses sms" TestRecDelTextKinds rec_del.go \
  'if w.Kind != "call" && w.Kind != "sms" && w.Kind != "mms" && ' 'if w.Kind != "call" && w.Kind != "mms" && '
mut "T8 recDelDetect accepts an unknown kind" TestRecDelTextKinds rec_del.go \
  $'\t}\n\treturn false\n}\n\n// recDelDetect returns' $'\t}\n\treturn true\n}\n\n// recDelDetect returns'
mut "T9 the plan line prints a body" TestRecTextPlanNoNames rec_text_plan.go \
  'var recTextSms = recTextKind[recSmsRow]{' $'var recTextLastBody string\n\nvar recTextSms = recTextKind[recSmsRow]{' \
  'r.read, r.seen, r.locked = f[0], f[1], f[2]' 'recTextLastBody = string(r.body.b); r.read, r.seen, r.locked = f[0], f[1], f[2]' \
  'kind, c.Ins, c.Del, c.Flg, c.Dup)' 'kind, c.Ins, c.Del, c.Flg, c.Dup) + " body=" + recTextLastBody'
mut "T10 the call reader takes an sms or mms deletion set" TestRecDelCallKindBoundary rec_wire.go \
  'if s.Del, err = recDelDecodeKind(b, "call"); err != nil {' 'if s.Del, err = recDelDecode(b); err != nil {'

# NWP-20261226-04: the per-record verdict (rec_verdict.go).
mut "Y1 both changed and different takes the local side" TestRecVerdictTable rec_verdict.go \
  'case lc && rc:' 'case lc && rc && !inB:'
mut "Y2 both changed but equal counted as a discard" TestRecVerdictTable rec_verdict.go \
  $'\t\t\t\tv.Same = append(v.Same, id)\n' $'\t\t\t\tv.Same = append(v.Same, id)\n\t\t\t\tif lc && rc {\n\t\t\t\t\tv.Discard = append(v.Discard, id)\n\t\t\t\t}\n'
mut "Y3 live absent read as a deletion" TestRecVerdictAbsence rec_verdict.go \
  'case inR:' 'case inR && !inB:'
mut "Y4 remote absent drops the live record" TestRecVerdictAbsence rec_verdict.go \
  'case inL:' 'case inL && !inB:'
mut "Y5 a deleted live id kept in Out" TestRecVerdictDeleted rec_verdict.go \
  $'\t\t\t\tv.Delete = append(v.Delete, id)\n' $'\t\t\t\tv.Delete = append(v.Delete, id)\n\t\t\t\tv.Out[id] = \'l\'\n'
mut "Y6 no base, both different, takes the local side" TestRecVerdictTable rec_verdict.go \
  'case lc && rc:' 'case lc && rc && inB:'
mut "Y7 recEventVerdict accepts a kind other than event" TestRecVerdictEvent rec_verdict.go \
  'if t.V != 1 || t.Kind != "event" {' 'if t.V != 1 || t.Kind == "" {'
mut "Y8 an id in the verdict line" TestRecVerdictNoNames rec_verdict.go \
  'return fmt.Sprintf("rec verdict %s: same=%d' 'return fmt.Sprintf("rec verdict %s%s: same=%d' \
  'kind, len(v.Same),' 'kind, func() string { for k := range v.Out { return " " + k }; return "" }(), len(v.Same),'

# NWP-20261227-01: the `#rec` text record sets v1 (rec_text_set.go).
mut "A1 the kind byte not checked" TestRecTextSetRefusals rec_text_set.go \
  'if len(b) == 0 || b[0] != kind {' 'if len(b) == 0 {'
mut "A2 the id not re-derived" TestRecTextSetRefusals rec_text_set.go \
  'if !bytes.Equal(id(mk, row), rid) {' 'if false && !bytes.Equal(id(mk, row), rid) {'
mut "A3 the records not sorted" TestRecTextSetOrder rec_text_set.go \
  'recTextSort(s)' 'recTextSort(s[:0])'
mut "A4 a media MMS encoded" TestRecTextSetMediaHeld rec_text_set.go \
  'if r.Row.media != 0 {' 'if false {'
mut "A5 the media field not checked on decode" TestRecTextSetMediaHeld rec_text_set.go \
  $'if m.class != \'v\' || string(m.b) != "0" {' 'if m.class == 0 {'
mut "A6 one SMS field dropped from the frame" TestRecTextSetBytesPinned rec_text_set.go \
  'for _, f := range recSmsSetFields(r) {' $'fs := recSmsSetFields(r)\n\tfor _, f := range fs[:7] {'
mut "A7 trailing bytes accepted" TestRecTextSetRefusals rec_text_set.go \
  $'\tif len(b) != 0 {\n\t\treturn nil, errRecTextTrailing' $'\tif false {\n\t\treturn nil, errRecTextTrailing'

# NWP-20261227-02: the `#rec` event record set (rec_event_set.go) and the deletion record's contact and event kinds.
mut "J1 the event id not re-derived" TestRecEventSetRefusals rec_event_set.go \
  'if !bytes.Equal(recEventID(mk, row), id) {' 'if false {'
mut "J2 a deleted event accepted" TestRecEventSetRefusals rec_event_set.go \
  $'\t\tif recEventIsDeleted(row) {\n\t\t\treturn nil, errRecEventSetDeleted\n\t\t}\n' ''
mut "J3 the reminders dropped from the record" TestRecEventSetRoundTrip rec_event_set.go \
  ', b: r.reminders})' '})'
mut "J4 the event records unsorted" TestRecEventSetOrder rec_event_set.go \
  $'\tsort.Slice(s, func(i, j int) bool { return s[i].ID < s[j].ID })\n' $'\t_ = sort.Slice\n'
mut "J5 the digests keyed by uid" TestRecEventSetDigests rec_event_set.go \
  'out[r.ID] = hex.EncodeToString(recEventDigest(mk, id, r.Row))' 'out[hex.EncodeToString(r.Row.uid.b)] = hex.EncodeToString(recEventDigest(mk, id, r.Row))'
mut "J6 recDelDecode refuses event" TestRecDelSlice5Kinds rec_del.go \
  ' && w.Kind != "event" {' ' {'
mut "J7 recDelDetect refuses a contact base" TestRecDelSlice5Kinds rec_del.go \
  'return t.V == 1 || t.V == 2' 'return false'
# NWP-20261228-08: the `#rec` contact record set (rec_contact_set.go).
mut "Z1 the contact kind byte not checked" TestRecContactSetRefusals rec_contact_set.go \
  'if len(b) == 0 || b[0] != recContactSetKind {' 'if len(b) == 0 {'
mut "Z2 the contact id not re-derived" TestRecContactSetRefusals rec_contact_set.go \
  'if !bytes.Equal(recContactID(mk, nf.b), id) {' 'if false {'
mut "Z3 the contact records not sorted" TestRecContactSetOrder rec_contact_set.go \
  $'\tsort.Slice(s, func(i, j int) bool { return s[i].ID < s[j].ID })\n' $'\t_ = sort.Slice\n'
mut "Z4 a deleted contact encoded" TestRecContactSetLeftOut rec_contact_set.go \
  'r.nid == "+" || r.deleted != "0" {' 'r.nid == "+" {'
mut "Z5 the d-row order not checked" TestRecContactSetRefusals rec_contact_set.go \
  $'\t\t\tif l < last {\n\t\t\t\treturn nil, errRecContactSetRowOrder' $'\t\t\tif false && l < last {\n\t\t\t\treturn nil, errRecContactSetRowOrder'
mut "Z6 one d field dropped from the frame" TestRecContactSetBytesPinned rec_contact_set.go \
  $'\t\tfor _, f := range d {\n\t\t\tb = recFrame(b, f)' $'\t\tfor _, f := range d[1:] {\n\t\t\tb = recFrame(b, f)'
mut "Z7 trailing bytes after a contact set accepted" TestRecContactSetRefusals rec_contact_set.go \
  $'\tif len(b) != 0 {\n\t\treturn nil, errRecContactSetTrailing' $'\tif false {\n\t\treturn nil, errRecContactSetTrailing'

# NWP-20261228-04: the texts' sign-in plans and their two daemon verbs (rec_text_wire.go).
mut "W1 the text plan built under measure" TestRecTextWireSigninPlan rec_text_wire.go \
  $'if !recOn() {\n\t\treturn\n\t}\n\tboth :=' $'if convergeMode() == cvOff {\n\t\treturn\n\t}\n\tboth :='
mut "W2 the remote text deletions left in the base" TestRecTextWireSigninPlan rec_text_wire.go \
  'delete(t.IDs, id)' 'delete(t.IDs, "")'
mut "W3 GET-REC-TEXT-PLAN serves the other kind's plan" TestRecTextWireVerbs rec_text_wire.go \
  'plan := recWireFile(name, pass, kind+"plan")' 'plan := recWireFile(name, pass, map[string]string{"sms": "mms", "mms": "sms"}[kind]+"plan")'
mut "W4 REC-TEXT-PLAN-DONE joins the ids with failed > 0" TestRecTextWireVerbs rec_text_wire.go \
  'if c[3] == 0 {' 'if c[3] <= 1 {'
mut "W9 a body in a sign-in line" TestRecTextWireNoNames rec_text_wire.go \
  'fmt.Fprintf(out, "%s skip=%d\n", recTextPlanLine(k.name, c), skip)' \
  'fmt.Fprintf(out, "%s skip=%d %s\n", recTextPlanLine(k.name, c), skip, func() string { if len(rows) > 0 { return k.row(rows[0])[4] }; return "" }())'

# NWP-20261229-02: the contacts' and events' sign-in plans and their two daemon verbs (rec_record_wire.go).
mut "Q1 the record plan built under measure" TestRecRecordWireSigninPlan rec_record_wire.go \
  'if !recOn() {' 'if convergeMode() == cvOff {'
mut "Q2 the record base taken from the remote set" TestRecRecordWireSigninPlan rec_record_wire.go \
  'v, ok := k.verdict(t, t, remoteDig, remoteDel)' \
  'v, ok := k.verdict(recBaseTable{V: t.V, Kind: t.Kind, IDs: remoteDig}, t, remoteDig, remoteDel)'
mut "Q3 the remote record deletions left in the base" TestRecRecordWireSigninPlan rec_record_wire.go \
  'delete(t.IDs, id)' 'delete(t.IDs, "")'
mut "Q4 REC-RECORD-PLAN-DONE adds without overwriting" TestRecRecordWireVerbs rec_record_wire.go \
  'if t.IDs[p[0]] != p[1] {' 'if _, held := t.IDs[p[0]]; !held {'
mut "Q5 REC-RECORD-PLAN-DONE moves the base with failed > 0" TestRecRecordWireVerbs rec_record_wire.go \
  'if c[3] == 0 {' 'if c[3] <= 1 {'
mut "Q6 a nid in a daemon line" TestRecRecordWireNoNames rec_record_wire.go \
  'fmt.Fprintf(os.Stderr, "[logind] get-rec-record-plan: %s n=%d\n", kind, n)' \
  'fmt.Fprintf(os.Stderr, "[logind] get-rec-record-plan: %s n=%d %s\n", kind, n, bytes.SplitN(b, []byte("\n"), 2)[0])'

# roamd mutants: each must fail EVERY named case (a `;` list of case prefixes) under EVERY shell. R1-R4 and G1-G4 run
# on each mutant: smut mutates rec_base_call, rmut the sign-in region.
judge() { # judge <label> <want list> <shell> <failed count>: prints the verdict; 0 only for a conviction
  local label="$1" want="$2" sh="$3" f="$4" w miss="" IFS=';'
  for w in $want; do [[ "$FAILED" == *"|$w"* ]] || miss="$miss $w"; done
  if [ "$f" -ge 99 ]; then echo "  BROKEN    $label [$sh] -- a case could not run"; return 1
  elif [ "$f" -gt 0 ] && [ -z "$miss" ]; then echo "  convicted $label [$sh]"
  elif [ "$f" -gt 0 ]; then echo "  WRONG-TEST $label [$sh] --$miss did not fail ($FAILED)"; return 1
  else echo "  SURVIVED  $label [$sh]"; return 1; fi
}
rjudge() { # rjudge <label> <want list> <shell> <both's file arguments>...: one roamd mutant under one shell
  local label="$1" want="$2" sh="$3"; shift 3
  both "$sh" "$@"
  judge "$label" "$want" "$sh" "$?"
}
# A roamd judge runs shell stubs, no compile: no settle time, and 256 MB is room for one.
rrun() { MJ_SETTLE=0 MJ_MEM_MB=256 mj_run "$1 [$3]" rjudge "$@"; }
both() { # both <shell> <fn file> <sms fn file> <contact fn file> <region file> [<save fn file>] [<event fn file>]:
  # R1-R4 and K1-K2, S1-S7, H1-H3, G1-G4, L1-L6 (NWP-20261225-04), then I1-I3 (NWP-20261225-08), quiet; FAILED and
  # the return hold all
  local f1 f2 f3 f4 f5 f6 F1 F2 F3 F4 F5
  cases "$1" "$2" quiet; f1=$?; F1=$FAILED
  scases "$1" "$3" quiet; f2=$?; F2=$FAILED
  ccases "$1" "$4" quiet; f4=$?; F4=$FAILED
  gcases "$1" "$2" "$3" "$5" quiet; f3=$?; F3=$FAILED
  lcases "$1" "${6:-$FNL}" quiet; f5=$?; F5=$FAILED
  ecases "$1" "${7:-$FNE}" quiet; f6=$?
  FAILED="$F1$F2$F4$F3$F5$FAILED"
  return $((f1 + f2 + f3 + f4 + f5 + f6 > 99 ? 99 : f1 + f2 + f3 + f4 + f5 + f6))
}
smut_in() { # smut_in <call|sms|contact|save|event> <label> <want list> <old line> <new line> [<old line> <new line>]...:
  # mutates rec_base_call, rec_base_sms, rec_base_contact, rec_save_call or rec_base_event (NWP-20261225-04,
  # NWP-20261225-06, NWP-20261225-08). NWP-20261229-04: each further pair is applied in turn to the mutant so far; every
  # old line must be there exactly once when its pair is applied, or the mutant is INERT (a failure, never a pass).
  local which="$1" label="$2" want="$3" old new src mf tf n sh
  case "$which" in sms) src=$FNS ;; contact) src=$FNC ;; save) src=$FNL ;; event) src=$FNE ;; *) src=$FN ;; esac
  shift 3
  if [ "$#" = 0 ] || [ $(($# % 2)) != 0 ]; then mj_now "  INERT     $label -- an incomplete <old> <new> pair" 1; return; fi
  mf=$(mktemp -p "$W" smut.XXXX) || { mj_now "  INERT     $label" 1; return; }
  tf=$(mktemp -p "$W" smut.XXXX) || { mj_now "  INERT     $label" 1; return; }
  cat "$src" > "$mf"
  while [ "$#" -ge 2 ]; do
    old=$1; new=$2; shift 2
    n=$(awk -v o="$old" '$0 == o {n++} END {print n + 0}' "$mf")
    if [ "$n" != 1 ]; then mj_now "  INERT     $label -- the line is not there once" 1; return; fi
    awk -v o="$old" -v nw="$new" '$0 == o {$0 = nw} {print}' "$mf" > "$tf" && cat "$tf" > "$mf"
  done
  for sh in "${SHELLS[@]}"; do
    case "$which" in
      sms) rrun "$label" "$want" "$sh" "$FN" "$mf" "$FNC" "$REG" ;;
      contact) rrun "$label" "$want" "$sh" "$FN" "$FNS" "$mf" "$REG" ;;
      save) rrun "$label" "$want" "$sh" "$FN" "$FNS" "$FNC" "$REG" "$mf" ;;
      event) rrun "$label" "$want" "$sh" "$FN" "$FNS" "$FNC" "$REG" "$FNL" "$mf" ;;
      *) rrun "$label" "$want" "$sh" "$mf" "$FNS" "$FNC" "$REG" ;;
    esac
  done
}
smut() { smut_in call "$@"; }   # smut <label> <want list> <old line> <new line>: rec_base_call
ssmut() { smut_in sms "$@"; }   # ssmut <label> <want list> <old line> <new line>: rec_base_sms (NWP-20261224-04)
lsmut() { smut_in save "$@"; }  # lsmut <label> <want list> <old line> <new line>: rec_save_call (NWP-20261225-04)
csmut() { smut_in contact "$@"; }   # csmut <label> <want list> <old line> <new line>: rec_base_contact (NWP-20261225-06)
esmut() { smut_in event "$@"; } # esmut <label> <want list> <old line> <new line>: rec_base_event (NWP-20261225-08)
rmut() { # rmut <label> <want list> <awk program over the region>
  local label="$1" want="$2" prog="$3" mf sh
  mf=$(mktemp -p "$W" rmut.XXXX) || { mj_now "  INERT     $label" 1; return; }
  awk "$prog" "$REG" > "$mf"
  if cmp -s "$REG" "$mf"; then mj_now "  INERT     $label -- the region did not change" 1; return; fi
  for sh in "${SHELLS[@]}"; do
    rrun "$label" "$want" "$sh" "$FN" "$FNS" "$FNC" "$mf"
  done
}
smut "B8 roamd runs with the flag off" "R1 off;G4 off" \
  '  case "${NOWHERE_CONVERGE:-}" in measure|1) ;; *) return 0 ;; esac' \
  '  case "${NOWHERE_CONVERGE:-}" in *) ;; esac'
smut "B9 roamd leaves the stage" "R2 on;G1 lane-D: the stage is gone" \
  '  rm -rf "$_st"   # the stage never outlives the call' \
  '  :'
# B12: the call log is read at the DE path again, where the provider keeps only calllog_shadow.db (NWP-20261201-47).
smut "B12 the call log read at the DE path" "R2 on;G1 lane-D: the agent gets the restored row;G2 no-lane-D: the agent gets the restored row" \
  '  local _db="/data/user/$1/com.android.providers.contacts/databases/calllog.db" _st="$STATE/recbase" _v="" _r _rs="" _sx=""' \
  '  local _db="/data/user_de/$1/com.android.providers.contacts/databases/calllog.db" _st="$STATE/recbase" _v="" _r _rs="" _sx=""'
# B11: the call moved to the top of the region, before the #de wait and the foreground restore (NWP-20261218-05).
rmut "B11 the read before the #de restore ends" "G1 lane-D: the #de restore ends before;G2 no-lane-D: the #de restore ends before" '
  /^        rec_base_call "\$uid"/ { next }
  $0 == "      if [ -n \"$_dpid\" ]; then" && !d { print "      rec_base_call \"$uid\""; d = 1 }
  { print }'
# NWP-20261224-04: rec_base_sms and its call site.
ssmut "V1 the SMS helper runs with the flag off" "S1 off;G4 off: neither helper ran" \
  '  case "${NOWHERE_CONVERGE:-}" in measure|1) ;; *) return 0 ;; esac' \
  '  case "${NOWHERE_CONVERGE:-}" in *) ;; esac'
ssmut "V2 the SMS stage kept after the call" "S2 on" \
  '  rm -rf "$_st"   # the stage never outlives the call' \
  '  :'
ssmut "V3 no DE fallback" "S3 DE only" \
  '  if [ ! -f "$_db" ]; then _db="/data/user_de/$1/com.android.providers.telephony/databases/mmssms.db"; _c=de; fi' \
  '  :'
ssmut "V4 the agent skipped with no db" "S4 no db: the agent runs" \
  '  if [ ! -f "$_db" ]; then _v="unread no-db"; _c=none' \
  '  if [ ! -f "$_db" ]; then echo "[roamd] rec base sms: unread no-db db=none (user $1)" >> "$LOG"; return 0'
ssmut "V6 db= dropped from the line" "S2 on (measure): roamd logs rc=0 db=ce" \
  '  echo "[roamd] rec base sms: rc=$_r db=$_c$_sx (user $1)" >> "$LOG"' \
  '  echo "[roamd] rec base sms: rc=$_r$_sx (user $1)" >> "$LOG"'
rmut "V5 the SMS call before rec_base_call" "G1 lane-D: call runs before sms" '
  /^        rec_base_sms "\$uid"/ { next }
  /^        rec_base_call "\$uid"/ { print "        rec_base_sms \"$uid\"" }
  { print }'
# NWP-20261225-04: slice 3 wired, roamd half. X1a/X1b the flag case widened to measure (K2, L1); X2 the push run on
# rc 3 (L3); X3 the commit run after a failed push (L4); X4 the stage kept (L6); X5 the call site moved before
# `_push vault` (L7, a static check, so it runs once, not per shell); X6 NOWHERE_REC_SET_RC not passed (K1).
smut "X1a the #rec restore widened to measure" "K2 measure (db yes, tool yes): no restore;K2 measure (db yes, tool yes): the line is today's" \
  '  if [ "${NOWHERE_CONVERGE:-}" = 1 ]; then' \
  '  if [ "${NOWHERE_CONVERGE:-}" = 1 ] || [ "${NOWHERE_CONVERGE:-}" = measure ]; then'
lsmut "X1b the save widened to measure" "L1 off (measure): nothing runs;L1 off (measure): no line" \
  '  [ "${NOWHERE_CONVERGE:-}" = 1 ] || return 0' \
  '  case "${NOWHERE_CONVERGE:-}" in measure|1) ;; *) return 0 ;; esac'
lsmut "X2 the push run on rc 3" "L3 rc 3: no push, no commit" \
  '  if [ "$_ok" = 1 ] && { { [ "$_r" = 0 ] && [ -f "$_st/out/call.set" ]; } || [ "$_q" = 0 ] || [ "$_cq" = 0 ] || [ "$_eq" = 0 ]; }; then' \
  '  if [ "$_ok" = 1 ] && { { { [ "$_r" = 0 ] || [ "$_r" = 3 ]; } && [ -f "$_st/out/call.set" ]; } || [ "$_q" = 0 ] || [ "$_cq" = 0 ] || [ "$_eq" = 0 ]; }; then'
lsmut "X3 the commit run after a failed push" "L4 push fails: no commit" \
  '    if [ "$_p" = 0 ]; then' \
  '    if :; then'
lsmut "X4 the stage kept" "L6 (publish): the stage is gone;L6 (rc 3): the stage is gone" \
  '  rm -rf "$_st"   # the stage never outlives the save' \
  '  :'
X6=$(grep -F '| NOWHERE_REC_SET="$STATE/recset" NOWHERE_REC_SET_RC="$_rs" ' "$FN")
smut "X6 NOWHERE_REC_SET_RC not passed" "K1 mode 1: rec-base gets NOWHERE_REC_SET and NOWHERE_REC_SET_RC=7" \
  "$X6" "${X6/ NOWHERE_REC_SET_RC=\"\$_rs\"/}"
X5=$(mktemp -p "$W" x5.XXXX) || exit 2
awk '/^    if \[ "\$stopped" = 0 \]; then rec_save_call "\$uid"; fi/ { next }
     $0 == "    _push vault \"$name\" \"$USERDIR\"" { print "    if [ \"$stopped\" = 0 ]; then rec_save_call \"$uid\"; fi" }
     { print }' "$ROAMD" > "$X5"
if [ "$(diff "$ROAMD" "$X5" | grep -c '^[<>]')" != 2 ]; then mj_now "  INERT     X5 the call site before _push vault" 1
elif [ "$(l7 "$X5")" != ok ]; then mj_now "  convicted X5 the call site before _push vault [static: L7]" 0
else mj_now "  SURVIVED  X5 the call site before _push vault" 1; fi
# NWP-20261228-06: the texts' save (lsmut on rec_save_call) and the SMS base's `#rec` (ssmut on rec_base_sms).
lsmut "X7 no copy-through" "L8 call 3, sms 0: out/ holds the restored call.set, call.del and sms.set when rec-save call starts;L2 publish: out/ holds the restored call.set" \
  '      if [ -f "$_st/in/$_f" ] && [ ! -L "$_st/in/$_f" ]; then cp "$_st/in/$_f" "$_st/out/$_f" 2>>"$LOG" || _ok=0; fi' \
  '      :'
lsmut "X8 the push only on the call kind's 0" "L8 call 3, sms 0: one push;L11 no call db: one push" \
  '  if [ "$_ok" = 1 ] && { { [ "$_r" = 0 ] && [ -f "$_st/out/call.set" ]; } || [ "$_q" = 0 ] || [ "$_cq" = 0 ] || [ "$_eq" = 0 ]; }; then' \
  '  if [ "$_ok" = 1 ] && [ "$_r" = 0 ] && [ -f "$_st/out/call.set" ]; then'
lsmut "X9 the copy despite a restore rc 1" "L10 restore 1: out/ holds nothing when rec-save call starts" \
  '  if [ "$_s" = 0 ]; then   # copy-through: every kind'"'"'s restored files ride the one push' \
  '  if :; then   # copy-through'
lsmut "X10 the sms kind skipped when the call db is missing" "L11 no call db: rec-save sms runs" \
  '  if [ ! -f "$_db" ]; then _v="unread no-db"' \
  '  if [ ! -f "$_db" ]; then rm -rf "$_st"; echo "[roamd] rec save call: set=$_s unread no-db (user $1)" >> "$LOG"; return 0'
ssmut "X11 rec_base_sms restores under measure" "S9 measure (db ce, tool yes): no restore;S9 measure (db ce, tool yes): the line is today's" \
  '  if [ "${NOWHERE_CONVERGE:-}" = 1 ]; then' \
  '  if [ "${NOWHERE_CONVERGE:-}" = 1 ] || [ "${NOWHERE_CONVERGE:-}" = measure ]; then'
X12=$(grep -F 'NOWHERE_REC_SET="$STATE/recset-sms" NOWHERE_REC_SET_RC="$_rs" ' "$FNS" | grep -F 'sms </dev/null')
ssmut "X12 NOWHERE_REC_SET dropped from rec_base_sms's no-db path" "S8 mode 1, no db (restore 0): rec-base gets NOWHERE_REC_SET;S8 mode 1, no db (restore 1): rec-base gets NOWHERE_REC_SET" \
  "$X12" "${X12/NOWHERE_REC_SET=\"\$STATE\/recset-sms\" /}"
X14=$(grep -F 'rec-save s3 "$(pw "$name")" "$(pw "$pass")" call </dev/null' "$FNL")
lsmut "X14 the skipped call writer not run" "L14 call 0 and the push fails, then no call db and sms 0: the commit does not advance the unpublished call base;L5 no db: the call writer runs on an empty stdin, with no out/" \
  "$X14" '    :'
X15=$(grep -F 'rec-save s3 "$(pw "$name")" "$(pw "$pass")" sms </dev/null' "$FNL")
lsmut "X15 the skipped sms writer not run" "L14 sms 0 and the push fails, then no text db and call 0: the commit does not advance the unpublished sms base;L2 publish, no text db: the sms writer runs on an empty stdin, with no out/" \
  "$X15" '    :'
lsmut "X13 no repair after a writer removed its files" "L13 call 1 removes its files, sms 0: the push carries the restored call.set;L13 sms 1 removes its files, call 0: the push carries the restored sms.set" \
  '      if [ -f "$_st/in/$_f" ] && [ ! -L "$_st/in/$_f" ] && [ ! -e "$_st/out/$_f" ]; then cp "$_st/in/$_f" "$_st/out/$_f" 2>>"$LOG" || _ok=0; fi' \
  '      :'
# NWP-20261225-06: rec_base_contact.
csmut "U1 the contact helper runs with the flag off" "H1 off" \
  '  case "${NOWHERE_CONVERGE:-}" in measure|1) ;; *) return 0 ;; esac' \
  '  case "${NOWHERE_CONVERGE:-}" in *) ;; esac'
csmut "U2 the contact stage kept after the call" "H2 on" \
  '  rm -rf "$_st"   # the stage never outlives the call' \
  '  :'
csmut "U3 the contact agent skipped with no db" "H3 no db: the agent runs" \
  '  if [ ! -f "$_db" ]; then _v="unread no-db"' \
  '  if [ ! -f "$_db" ]; then echo "[roamd] rec base contact: unread no-db (user $1)" >> "$LOG"; return 0'
# NWP-20261225-08: rec_base_event.
esmut "O1 the calendar helper runs with the flag off" "I1 off" \
  '  case "${NOWHERE_CONVERGE:-}" in measure|1) ;; *) return 0 ;; esac' \
  '  case "${NOWHERE_CONVERGE:-}" in *) ;; esac'
esmut "O2 the calendar stage kept after the call" "I2 on" \
  '  rm -rf "$_st"   # the stage never outlives the call' \
  '  :'
esmut "O3 the agent skipped with no calendar db" "I3 no db: the agent runs" \
  '  if [ ! -f "$_db" ]; then _v="unread no-db"' \
  '  if [ ! -f "$_db" ]; then echo "[roamd] rec base event: unread no-db (user $1)" >> "$LOG"; return 0'
# NWP-20261229-04: the contacts' and the calendar's save (lsmut on rec_save_call) and their bases' `#rec` (csmut, esmut).
lsmut "X16 the push ignores the contact kind's 0" "L15 call 3, sms 3, contact 0: one push" \
  '  if [ "$_ok" = 1 ] && { { [ "$_r" = 0 ] && [ -f "$_st/out/call.set" ]; } || [ "$_q" = 0 ] || [ "$_cq" = 0 ] || [ "$_eq" = 0 ]; }; then' \
  '  if [ "$_ok" = 1 ] && { { [ "$_r" = 0 ] && [ -f "$_st/out/call.set" ]; } || [ "$_q" = 0 ] || [ "$_eq" = 0 ]; }; then'
lsmut "X17 an exit 2 read as written" "L16 event 2 alone: no push;L16 event 2 alone: no commit" \
  '  if [ "$_ok" = 1 ] && { { [ "$_r" = 0 ] && [ -f "$_st/out/call.set" ]; } || [ "$_q" = 0 ] || [ "$_cq" = 0 ] || [ "$_eq" = 0 ]; }; then' \
  '  if [ "$_ok" = 1 ] && { { [ "$_r" = 0 ] && [ -f "$_st/out/call.set" ]; } || [ "$_q" = 0 ] || [ "$_cq" = 0 ] || [ "$_eq" = 0 ] || [ "$_eq" = 2 ]; }; then'
X18=$(grep -F '  if [ ! -f "$_cdb" ]; then _cw="unread no-db"' "$FNL")
lsmut "X18 the event writer skipped when contacts2.db is missing" "L17 no contacts db: rec-save event runs;L17 no contacts db: one push" \
  "$X18" '  if [ ! -f "$_cdb" ]; then rm -rf "$_st"; echo "[roamd] rec save contact: unread no-db (user $1)" >> "$LOG"; return 0'
csmut "X19 rec_base_contact restores under measure" "H6 measure (db yes, tool yes): no restore;H6 measure (db yes, tool yes): the line is today's" \
  '  if [ "${NOWHERE_CONVERGE:-}" = 1 ]; then' \
  '  if [ "${NOWHERE_CONVERGE:-}" = 1 ] || [ "${NOWHERE_CONVERGE:-}" = measure ]; then'
X20=$(grep -F 'NOWHERE_REC_SET="$STATE/recset-event" NOWHERE_REC_SET_RC="$_rs" ' "$FNE" | grep -F 'event </dev/null')
esmut "X20 NOWHERE_REC_SET dropped from rec_base_event's no-db path" "I5 mode 1, no db (restore 0): rec-base gets NOWHERE_REC_SET;I5 mode 1, no db (restore 1): rec-base gets NOWHERE_REC_SET" \
  "$X20" "${X20/NOWHERE_REC_SET=\"\$STATE\/recset-event\" /}"
# X21: the repair moved before the record writers. The original guard never runs (`if false`), and a one-line copy of
# the whole repair loop runs just before the contact writer, so the contact writer's removal is never repaired.
X21G=$(grep -F '  if [ "$_s" = 0 ]; then   # repair:' "$FNL")
X21L=$(grep -F '      if [ -f "$_st/in/$_f" ] && [ ! -L "$_st/in/$_f" ] && [ ! -e "$_st/out/$_f" ]; then' "$FNL" | sed 's/^ *//')
X21C=$(printf '%s\n' "$X18" | sed 's/^ *//')
lsmut "X21 the repair loop moved before the record writers" "L18 contact 1 removes its files, event 0: the push carries the restored contact.set;L18 contact 1 removes its files, event 0: the push carries every kind" \
  "$X21G" '  if false; then' \
  "$X18" "  if [ \"\$_s\" = 0 ]; then for _f in \$_ks; do $X21L; done; fi; $X21C"
# NWP-20270103-01: the part-bytes measurement. PB1-PB3 on rec_base_sms (ssmut), PB4-PB7 on the agent (mut).
ssmut "PB1 the rc trailer ignored" "S12 find exits 1 (measure): the agent gets unread;S12 find exits 1 (1): the agent gets unread" \
  '        if (bad || rc != "nowhere-rc=0") { print "unread"; exit }' '        if (bad) { print "unread"; exit }'
ssmut "PB2 the digits check dropped" "S13 find prints a non-digit line (measure): the agent gets unread;S13 find prints a non-digit line (1): the agent gets unread" \
  '      { bad = 1 }' '      { next }'
ssmut "PB8 a second rc trailer accepted" "S13 find prints its own rc trailer (measure): the agent gets unread;S13 find prints its own rc trailer (1): the agent gets unread" \
  '      /^nowhere-rc=/ { if (rc != "") bad = 1; rc = $0; next }' '      /^nowhere-rc=/ { rc = $0; next }'
PB3=$(grep -F '| NOWHERE_MMS_PARTS="$_pp" NOWHERE_REC_SET="$STATE/recset-sms" ' "$FNS")
ssmut "PB3 NOWHERE_MMS_PARTS not passed on the mode-1 call" "S10 app_parts (1): the agent gets 3 90001 70000" \
  "$PB3" "${PB3/NOWHERE_MMS_PARTS=\"\$_pp\" /}"
mut "PB4 a bucket bound made <=" TestRecMmsBytesBucket rec_sms.go \
  '		if n < b.lt {' '		if n <= b.lt {'
mut "PB5 media_msgs counts every mms row" TestRecSmsRun rec_sms.go \
  '		if r.media > 0 {' '		if r.media >= 0 {'
mut "PB6 the part-bytes tail required" TestSigninSummaryRecMmsParts signin_summary.go \
  ' part_max=(` + signinSummaryBytesWords + `))?$`)' ' part_max=(` + signinSummaryBytesWords + `))$`)'
mut "PB7 the unparsed env value printed raw" TestRecSmsRun rec_sms.go \
  'pf, pb, px := recMmsPartsMeasure(os.Getenv("NOWHERE_MMS_PARTS"))' 'pf, pb, px := os.Getenv("NOWHERE_MMS_PARTS"), "?", "?"'
mj_drain; fails=$((fails + MJ_FAILS))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
