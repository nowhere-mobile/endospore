package main

// NWP-20261122-09: A SIGN-IN'S RESTORE AND PARKED SUMMARY AS ISSUE-REPORT STATUS KEYS.
//
// The backlog row "An issue report's logs sections keep only the last 299 lines of each log, so a sign-in's own
// summary lines ... roll out under the Auto sweep's per-app lines before the report is sent": the `restore:` line,
// the Q106 share line (mediaUserShareLine) and od_parked_report's "IN parked data of ..." line go only to the logs,
// and after a long Auto sweep the report's trimmed tail no longer holds them. Status keys are never trimmed.
//
// So the `in` op writes them a second time, to $STATE/signin-summary.<uid> (the state tmpfs). The `in` arm exports
// NOWHERE_SIGNIN_SUMMARY for that uid only; every sign-in is a new user, so a refused or later attempt writes
// another uid's file and never touches a live or parked session's. Four writers append (handleSigninHome three lines
// at once, the others one line each):
//
//	v=1 scope=<vault|de|media|apps|sys> ms=<n> chunks=<n> cached=<n> fetched=<n> heal_ms=<n> store_reads=<n> cap_calls=<n>
//	    fetched_bytes=<n> wait_ms=<n> write_ms=<n> unfetched_pkgs=<n> unfetched_bytes=<n> unfetched_chunks=<n>
//	    (scope=media only) ... user_files=<n> user_bytes=<n> other_files=<n> other_bytes=<n>, or ... indexed=0   signinSummaryAppend
//	    (after user_files.. only, when mediaRestorePlan ran) ... split=<0|1> bg_files=<n> bg_bytes=<n> pre_other_files=<n>
//	    pre_other_bytes=<n>
//	v=1 parked apps=<n> ce_kib=<n> de_kib=<n>, or v=1 parked apps=<n> size=unknown   od_parked_report (roamd)
//	v=1 phase=<in|reap|reown|acct|in_vault|in_lanes|in_tail> ms=<n> [procs=<n>]      _ssum (roamd)
//	v=1 phase=<tail_mediad|tail_surface|tail_ks|tail_hold|tail_claims|tail_reap|tail_bt|tail_btwait> ms=<n> [procs=<n>]
//	                                                                                 _ssum (roamd, the landing tail)
//	v=1 phase=<home|create|switch> ms=<n>                                            handleSigninHome (SIGNIN-HOME, the gate)
//	v=1 appsindex pkgs=<n>                                                           signinSummaryAppendApps
//	v=1 appsseal stored=<n> dormant=<n> adopted=<n> carried=<n> dropped=<n> published=<n> lost=<n> vanished=<n>
//	    guard=<none|passed|refused>                                                  signinSummaryAppendApps (apps_seal_evidence.go)
//	v=1 recbase kind=call rows=<n> dup=<n> field_bytes=<n> table_bytes=<n>         recBaseSummaryAppend (rec_base.go)
//	v=1 recbase kind=sms rows=<n> dup=<n> field_bytes=<n> table_bytes=<n>          recSmsSummaryAppend (rec_sms.go)
//	v=1 recbase kind=mms rows=<n> dup=<n> field_bytes=<n> media=<n> table_bytes=<n>
//	    [media_msgs=<n> part_files=<n|?> part_bytes=<bucket|?> part_max=<bucket|?>]  recSmsSummaryAppend (rec_sms.go)
//	v=1 recbase kind=contact rows=<n> unminted=<n> multi=<n> deleted=<n> dup=<n> synced=<n> field_bytes=<n>
//	    table_bytes=<n>                                                              recContactSummaryAppend (rec_contact.go)
//	v=1 recbase kind=event rows=<n> nouid=<n> deleted=<n> dup=<n> synced=<n> field_bytes=<n> table_bytes=<n>
//	                                                                                 recEventSummaryAppend (rec_event.go)
//	v=1 mem phase=<gate|start|home> avail_kib=<n> swap_used_kib=<n>                 signinMemPublish, the start job, signinMemHome (signin_mem.go)
//	v=1 mem daemon_hwm_kib=<n>                                                       signinMemHome (signin_mem.go)
//	v=1 est lo=<ms> hi=<ms> n=<k>                                                     signinSummaryAppend (signin_estimate.go)
//	v=1 hist i=<0..4> ver=<a.b.c> home=<ms> create=<v> switch=<v> in=<v> in_vault=<v> in_lanes=<v> in_tail=<v>
//	    reown=<v> grant=<v> fetched=<v>, each <v> digits or `-`                      signinSummaryAppend (signinHistLines)
//
// NWP-20261217-03 (backlog: All of shared storage restores after the gate, ...): the user_files.. form may end in the
// split mediaRestorePlan made. The group is optional, as a restore that never planned (a test, an older caller) has
// none, and it is refused on an indexed=0 line and on any other scope.
//
// The scope line's fields are mandatory: the file is on the tmpfs, so the image that reads it is the image that wrote it.
//
// An in-session report reads the file of ITS session's uid into these keys, digits only:
//
//	signin_<scope>_ms        "<n>" the restore's restore=<n>ms LESS its heal, for scope vault, de, media, apps or sys
//	signin_<scope>_chunks    "<n>" the head's chunk count
//	signin_<scope>_cached    "<n>" chunks read from the chunk cache
//	signin_<scope>_fetched   "<n>" chunks fetched from the store
//	signin_<scope>_store_reads "<n>" store object reads of that whole restore process, head and retries included
//	signin_<scope>_cap_calls "<n>" gateway cap round trips of that whole restore process, single and batch
//	signin_<scope>_fetched_bytes "<n>" sealed bytes fetched from the store by that whole restore process, heal included (pairs with _fetched)
//	signin_<scope>_wait_ms   "<n>" the ordered writer waiting for the next chunk from the store
//	signin_<scope>_write_ms  "<n>" the untar consuming the chunks: its creates, writes and per-file fsync
//	signin_<scope>_unfetched_pkgs "<n>" packages the parked skip left unfetched (0 when the skip is off)
//	signin_<scope>_unfetched_bytes "<n>" their plaintext bytes
//	signin_<scope>_unfetched_chunks "<n>" their chunks
//	signin_heal_ms           "<n>" the heal's time, summed over the scopes (the vault and #de heal; any scope line gives it)
//	signin_media_user_files  "<n>" Q106 user-media essential files (mediaUserShare)
//	signin_media_user_bytes  "<n>" their plaintext bytes
//	signin_media_other_files "<n>" the other essential files
//	signin_media_other_bytes "<n>" their plaintext bytes
//	signin_media_indexed     "1" the head carries the per-file index, "0" it does not
//	signin_media_split       "1" the restore streamed only the pre-gate part (mediaRestorePlan), "0" it restored the whole set
//	signin_media_bg_files    "<n>" essential files the split left to the background restore after the gate (0 with no split)
//	signin_media_bg_bytes    "<n>" their plaintext bytes
//	signin_media_pre_other_files "<n>" "other" essential files (not user media) that restored before the gate
//	signin_media_pre_other_bytes "<n>" their plaintext bytes (the selected files' sizes, not the sealed bytes fetched)
//	signin_parked_apps       "<n>" On-demand/Auto apps whose data the restores fetched only to park
//	signin_parked_ce_kib     "<n>" their CE size (absent when du gave no size)
//	signin_parked_de_kib     "<n>" their DE size (likewise)
//	signin_in_ms             "<n>" this roamd run from its start to the `in` arm's OK reply (no key on a sign-in that did not land)
//	signin_reap_ms           "<n>" reap_retry_run and userdir_recheck before the arm, plus reap_stale_ondemand and reap_orphan_provisioned
//	signin_reown_ms          "<n>" the wait for the CE reown and relabel (a background job beside the #de restore, so only the wait counts, NWP-20261210-04), the #de tree's reown and relabel and the #media tail, added
//	signin_acct_ms           "<n>" acct_restore, which holds the #sys restore
//	signin_in_vault_ms       "<n>" the vault restore, from its start beside in_lanes_early to TIMING in-vault, on the
//	                         landing path and on the failed one (NWP-20261226-10)
//	signin_in_lanes_ms       "<n>" the restore lanes, from their start in in_lanes_early to TIMING in-lanes (the join):
//	                         they run beside the vault and beside the foreground's CE and DE work
//	signin_in_tail_ms        "<n>" the tail after the verdict, from its start to TIMING in-tail
//	signin_tail_<step>_ms    "<n>" one step of that tail, from its start to its TIMING in-tail-<step> line
//	                         (NWP-20261228-13): mediad (stop_mediad), surface (the .out files, the Keystore part and
//	                         the prefs), ks (ks_signin_reset, keystore_restore and the #drm lay-down: INSIDE surface,
//	                         so never add the two), hold (hold_ondemand and od_parked_report), claims (the marker
//	                         resets and the claims install), reap (the landing reap alone; signin_reap_ms holds it and
//	                         the pre-arm reap), bt (the Bluetooth job, which runs BESIDE the others, so the steps do
//	                         not add up to in_tail) and btwait (the join's wait for that job)
//	signin_<phase>_procs     "<n>" the processes the phone started during that phase (in, reap, reown, acct, in_vault,
//	                         in_lanes, in_tail or a tail_<step>; added as its ms are; NWP-20261224-10), absent when no
//	                         line of the phase carried a count. The count is system-wide during the step: in_lanes
//	                         holds the concurrent CE and DE work, in holds all three sub-steps (NWP-20261226-10), and
//	                         each tail step holds the Bluetooth job's processes while that job runs (NWP-20261228-13)
//	signin_apps_index_pkgs   "<n>" the restored #apps head's app-index lines (the placeholders the sign-in can raise)
//	signin_home_ms           "<n>" the gate's Unlock or Create tap to ACTION_USER_SWITCHED for this user (NWP-20261211-16)
//	signin_create_ms         "<n>" the gate's createroamuser-total: user creation and the SSAID seed
//	signin_switch_ms         "<n>" the gate's switchToUser to ACTION_USER_SWITCHED: the switch alone
//	signin_recbase_call_rows "<n>" the call log rows the call base table read (NWP-20261217-05; only with NOWHERE_CONVERGE)
//	signin_recbase_call_dup  "<n>" the rows whose identity an earlier row already had
//	signin_recbase_call_field_bytes "<n>" the payload a `#rec` call record would hold, summed over the rows
//	signin_recbase_call_table_bytes "<n>" the base table file's size
//	signin_recbase_sms_{rows,dup,field_bytes,table_bytes} "<n>" the same four for the sms base table (NWP-20261224-02;
//	                         only with NOWHERE_CONVERGE): field_bytes is an SMS record's address, body and integers
//	signin_recbase_mms_{rows,dup,field_bytes,media,table_bytes} "<n>" the same for the mms base table; field_bytes is an
//	                         MMS record's m_id, integers, addr tokens and text parts, media the summed other-part count
//	signin_recbase_mms_{media_msgs,part_files,part_bytes,part_max} the part-bytes measurement (NWP-20270103-01; only
//	                         when the line carries its tail): media_msgs "<n>" the MMS rows with media, part_files
//	                         "<n>" or "?" the files in app_parts, part_bytes and part_max their total and largest size
//	                         as a ladder word (0, lt16k ... lt1g, ge1g) or "?" (roamd could not read the dir)
//	signin_recbase_contact_{rows,unminted,multi,deleted,dup,synced,field_bytes,table_bytes} "<n>" the contacts base
//	                         table (NWP-20261225-06; only with NOWHERE_CONVERGE): rows the local raw contacts read,
//	                         unminted, multi, deleted and dup the rows it left out, synced the synced-account raw
//	                         contacts, field_bytes the `bytes` summed over the rows it holds
//	signin_recbase_event_{rows,nouid,deleted,dup,synced,field_bytes,table_bytes} "<n>" the calendar's base table
//	                         (NWP-20261225-08; only with NOWHERE_CONVERGE): rows the events in the table, nouid, deleted
//	                         and dup the events left out, synced the synced-account events counted and never read
//	signin_mem_<phase>_avail_kib "<n>" MemAvailable (KiB) at phase gate (SSAID-PREP received), start (15 s after the
//	                         gate sample) or home (SIGNIN-HOME) (NWP-20261218-11)
//	signin_mem_<phase>_swap_used_kib "<n>" SwapTotal less SwapFree (KiB) at that phase
//	signin_mem_daemon_hwm_kib "<n>" the login daemon's VmHWM (KiB) at SIGNIN-HOME: its peak RSS since it started, not
//	                         this sign-in's alone
//	signin_est_lo_ms         "<n>" the low end of the sign-in estimate this profile's past sign-ins on this phone gave
//	                         (NWP-20270102-17: signinRange over the restored vault manifest's SignIns)
//	signin_est_hi_ms         "<n>" its high end; set it against signin_home_ms to see the estimate against the actual
//	signin_est_n             "<n>" the past sign-ins it came from (1..5); no est keys when there were none
//	signin_hist_<i>          "ver=<a.b.c> home=<ms> create=<v> ... fetched=<v>" one kept past sign-in of this profile on
//	                         this phone (NWP-20270106-06): i=0 is the newest kept one, 4 the oldest; the current
//	                         sign-in is not among them, its own signin_* keys are beside it. ver is the release it ran
//	                         on, the rest are ms but fetched, the chunks its vault and #de restores fetched from the
//	                         store; `-` is not measured. The one key here that is not digits or one word.
//
// NWP-20270106-06 (backlog: A small profile's sign-in on husky has grown from about 95 s to 124 s over five releases,
// while the sign-in cuts shipped; docs/product-decisions.md 2026-12-23): the restore writes the hist lines under the
// est line's two conditions. No date or time of a sign-in, no unit id and no other phone's sample is in them. A hist
// line of any other shape is SKIPPED, as an est line is.
//
// NWP-20270102-17 (backlog: Show an estimated time left for the Auto sweep, sign-out and sign-in, from this profile's
// own past timings): the bare-vault restore writes the est line, not under NOWHERE_UNIT_SRC (another phone's head)
// and only when the history holds a sample of this phone. A later est line replaces the earlier. An est line of any
// other shape is SKIPPED, never making the whole file unreadable: the estimate and the hist lines are the lines the
// restore computes from data the store gave it.
//
// NWP-20261218-11 (backlog: A sign-in on an 8 GB phone runs out of memory: ...): a later line of one phase replaces the
// earlier, as the hwm line does. A sign-in with no SSAID-PREP to bind (key-only, offline, recovery) has no gate or
// start keys, never zeros (signin_mem.go's header).
//
// The three gate keys are written once per sign-in, after its switch (signin_home.go); a later line of one REPLACES the
// earlier, where the reown lines add. A Resume is not timed. They sit OUTSIDE the signin_in_ms sum below: home spans
// create, the gap before op=in, op=in itself, the grant and the switch, so it would count each of those twice.
//
// NWP-20261208-01 (backlog: "P1: On-demand apps that are not on the phone at a sign-out are dropped from the `#apps`
// code list, ..."): the lastseal keys describe the last #apps seal of THIS profile on THIS handset since boot. The
// record sits in the state tmpfs, which is wiped at power-off, so a sign-in after a reboot has no lastseal keys,
// never zeros. A seal refused before its carry block leaves no record either.
//
//	lastseal_apps_stored     "<n>" the app-index lines of the head that seal read
//	lastseal_apps_dormant    "<n>" the dormant lines roamd offered (NOWHERE_APPS_DORMANT; 0 when it offered none)
//	lastseal_apps_adopted    "<n>" the dormant packages adopted over a head with no line for them
//	lastseal_apps_carried    "<n>" the packages the index union carried that the handset did not stage
//	lastseal_apps_dropped    "<n>" the packages the union dropped as deleted from the account
//	lastseal_apps_published  "<n>" the app-index lines of the head that seal built (0 when it stopped before it)
//	lastseal_apps_lost       "<n>" the packages that kept their deferred bytes but lost their index line
//	lastseal_apps_vanished   "<n>" the packages absent with nothing declaring their removal
//	lastseal_apps_guard      "none" the seal stopped before the presence guard, "passed" the guard let it
//	                         through (not proof of the upload), "refused" the guard refused it
//
// NWP-20261224-10 (backlog: A sign-in starts a process for nearly every step, and on a phone where a process start is
// expensive that roughly doubles the sign-in): a phase line may end in procs=<n>, the difference of /proc/stat's
// `processes` counter across the step (roamd's _pc). The counter is system-wide and counts every fork, threads
// included, so a step's count includes concurrent work; the phases overlap (in holds the others), so their counts do
// not add up to a total. The field is optional: a step whose counter read failed (no proc_stat read on the image, a bad
// value, an end below its start) writes the line without it. Its key follows the ms key's rule: the reap and reown
// lines add, a once-phase's later line replaces, and a later once-phase line without the field removes the key.
//
// NWP-20261130-08 (backlog: The sign-in summary still cannot say where a fifth of op=in goes): the keys account for the op:
//
//	signin_in_ms = vault_ms + heal_ms + de_ms + media_ms + apps_ms + reown_ms + acct_ms + reap_ms + the rest
//
// signin_sys_ms is NOT in that sum, because it is inside signin_acct_ms. The rest has no key in that sum: each restore's
// head and key resolution, keystore_restore, hold_ondemand and the small steps of the arm. (NWP-20261228-13: the last
// three are inside signin_in_tail_ms, and its tail_<step> keys split it; they are not terms of the sum above.)
//
// NWP-20261203-09 (backlog: A sign-in fetches every CE vault chunk fresh: nothing is cached across sessions, so a large
// profile spends 5-7 minutes on the vault alone): the six fields after cap_calls split each restore into the network
// (wait_ms, fetched_bytes) and the untar (write_ms), and carry the parked skip's counts (restore_split.go). They are
// mandatory: a scope line without them is unreadable.
//
// A missing file gives no keys. Any other read error, an oversized file or ANY line of another shape (but
// an est or hist line, skipped as above) gives signin_summary=unreadable alone. It never copies any other text: no profile name, no path, no package.
// Diagnostics only: nothing about what is restored, or when, changes.

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync/atomic"
)

// signinSummaryPrefix names a sign-in's file in the state tmpfs: signin-summary.<uid>.
const signinSummaryPrefix = "signin-summary."

// signinSummaryMaxBytes bounds what a report reads of the file. The 44 lines a sign-in writes (five scopes, parked,
// three reown, two reap, the other two roamd phases, the three `in` sub-steps, the eight tail steps, the three gate
// phases, appsindex, appsseal, the five recbase kinds, the three mem phases, the mem hwm, the estimate and the
// five hist lines) fit at their widest (TestSigninSummaryWidestFits).
// NWP-20261224-10: a 12-digit procs field adds 19 bytes to a phase line.
// NWP-20261225-06: the contact recbase line adds 174 bytes. NWP-20261226-10: the in_vault, in_lanes and in_tail lines
// add 161 bytes. NWP-20261228-13: the eight tail_<step> lines add 445 bytes, so twenty-one phase lines; the test
// logs the widest file at 4106 of 6144, over the old bound of 4096. NWP-20270102-17: the est line adds 46 bytes (4152).
// NWP-20270103-01: the mms line's part-bytes tail adds 76 bytes at its widest (4228).
// NWP-20270106-06: the five hist lines add 230 bytes each (5378).
const signinSummaryMaxBytes = 6144

// signinSummaryScope is the CLOSED map from the roam worker's NOWHERE_PHASE to a scope word. Any other phase writes
// nothing.
var signinSummaryScope = map[string]string{
	"apps":     "vault",
	"secure":   "de",
	"media":    "media",
	"appcode":  "apps",
	"accounts": "sys",
}

// signinSummaryScopeRe, signinSummaryParkedRe, signinSummaryPhaseRe, signinSummaryAppsIndexRe,
// signinSummaryAppsSealRe, signinSummaryRecBaseRe, signinSummaryRecSmsRe, signinSummaryRecMmsRe,
// signinSummaryRecContactRe, signinSummaryRecEventRe, signinSummaryMemRe and signinSummaryMemHWMRe are the file's only
// accepted line shapes.
var signinSummaryScopeRe = regexp.MustCompile(`^v=1 scope=(vault|de|media|apps|sys) ms=([0-9]{1,12}) chunks=([0-9]{1,12}) cached=([0-9]{1,12}) fetched=([0-9]{1,12}) heal_ms=([0-9]{1,12}) store_reads=([0-9]{1,12}) cap_calls=([0-9]{1,12}) fetched_bytes=([0-9]{1,15}) wait_ms=([0-9]{1,12}) write_ms=([0-9]{1,12}) unfetched_pkgs=([0-9]{1,12}) unfetched_bytes=([0-9]{1,15}) unfetched_chunks=([0-9]{1,12})(?: user_files=([0-9]{1,12}) user_bytes=([0-9]{1,15}) other_files=([0-9]{1,12}) other_bytes=([0-9]{1,15})| (indexed=0))?(?: split=([01]) bg_files=([0-9]{1,12}) bg_bytes=([0-9]{1,15}) pre_other_files=([0-9]{1,12}) pre_other_bytes=([0-9]{1,15}))?$`)
var signinSummaryParkedRe = regexp.MustCompile(`^v=1 parked apps=([0-9]{1,9})(?: ce_kib=([0-9]{1,12}) de_kib=([0-9]{1,12})| (size=unknown))$`)
var signinSummaryPhaseRe = regexp.MustCompile(`^v=1 phase=(in|reap|reown|in_vault|in_lanes|in_tail|tail_mediad|tail_surface|tail_ks|tail_hold|tail_claims|tail_reap|tail_bt|tail_btwait|acct|home|create|switch) ms=([0-9]{1,12})(?: procs=([0-9]{1,12}))?$`)

// signinSummaryOnce are the phases of which a later line REPLACES the earlier: the gate's one-per-sign-in record.
var signinSummaryOnce = map[string]bool{"home": true, "create": true, "switch": true}
var signinSummaryAppsIndexRe = regexp.MustCompile(`^v=1 appsindex pkgs=([0-9]{1,9})$`)
var signinSummaryAppsSealRe = regexp.MustCompile(`^v=1 appsseal stored=([0-9]{1,9}) dormant=([0-9]{1,9}) adopted=([0-9]{1,9}) carried=([0-9]{1,9}) dropped=([0-9]{1,9}) published=([0-9]{1,9}) lost=([0-9]{1,9}) vanished=([0-9]{1,9}) guard=(none|passed|refused)$`)
var signinSummaryRecBaseRe = regexp.MustCompile(`^v=1 recbase kind=call rows=([0-9]{1,9}) dup=([0-9]{1,9}) field_bytes=([0-9]{1,12}) table_bytes=([0-9]{1,12})$`)

// signinSummaryRecSmsRe and signinSummaryRecMmsRe are rec_sms.go's two lines (NWP-20261224-02). NWP-20270103-01: the
// mms line may end in the part-bytes tail, all four fields or none, each by its own closed pattern.
var signinSummaryRecSmsRe = regexp.MustCompile(`^v=1 recbase kind=sms rows=([0-9]{1,9}) dup=([0-9]{1,9}) field_bytes=([0-9]{1,12}) table_bytes=([0-9]{1,12})$`)
var signinSummaryRecMmsRe = regexp.MustCompile(`^v=1 recbase kind=mms rows=([0-9]{1,9}) dup=([0-9]{1,9}) field_bytes=([0-9]{1,12}) media=([0-9]{1,12}) table_bytes=([0-9]{1,12})(?: media_msgs=([0-9]{1,9}) part_files=([0-9]{1,9}|\?) part_bytes=(` + signinSummaryBytesWords + `) part_max=(` + signinSummaryBytesWords + `))?$`)

// signinSummaryBytesWords is rec_sms.go's recMmsBytesBucket ladder and `?`, as one regexp alternation.
const signinSummaryBytesWords = `0|lt16k|lt64k|lt256k|lt1m|lt4m|lt16m|lt64m|lt256m|lt1g|ge1g|\?`

// signinSummaryRecContactRe is rec_contact.go's line (NWP-20261225-06); signinSummaryRecContactKeys names its groups.
var signinSummaryRecContactRe = regexp.MustCompile(`^v=1 recbase kind=contact rows=([0-9]{1,9}) unminted=([0-9]{1,9}) multi=([0-9]{1,9}) deleted=([0-9]{1,9}) dup=([0-9]{1,9}) synced=([0-9]{1,9}) field_bytes=([0-9]{1,12}) table_bytes=([0-9]{1,12})$`)
var signinSummaryRecContactKeys = []string{"rows", "unminted", "multi", "deleted", "dup", "synced", "field_bytes", "table_bytes"}

// signinSummaryRecEventRe is rec_event.go's line (NWP-20261225-08).
var signinSummaryRecEventRe = regexp.MustCompile(`^v=1 recbase kind=event rows=([0-9]{1,9}) nouid=([0-9]{1,9}) deleted=([0-9]{1,9}) dup=([0-9]{1,9}) synced=([0-9]{1,9}) field_bytes=([0-9]{1,12}) table_bytes=([0-9]{1,12})$`)

// signinSummaryRecEventKeys are its seven counts, in the line's order.
var signinSummaryRecEventKeys = []string{"rows", "nouid", "deleted", "dup", "synced", "field_bytes", "table_bytes"}

var signinSummaryMemRe = regexp.MustCompile(`^v=1 mem phase=(gate|start|home) avail_kib=([0-9]{1,12}) swap_used_kib=([0-9]{1,12})$`) // NWP-20261218-11
var signinSummaryMemHWMRe = regexp.MustCompile(`^v=1 mem daemon_hwm_kib=([0-9]{1,12})$`)

// signinSummaryEstRe is the sign-in estimate's line (NWP-20270102-17); a line with signinSummaryEstPrefix that does not
// match it is skipped, and so is the bare `v=1 est` a truncated write leaves.
var signinSummaryEstRe = regexp.MustCompile(`^v=1 est lo=([0-9]{1,12}) hi=([0-9]{1,12}) n=([0-9]{1,3})$`)

const signinSummaryEstPrefix = "v=1 est "

// signinSummaryHistRe is one kept past sign-in's line (NWP-20270106-06): its index, then the text the key carries. A
// line with signinSummaryHistPrefix that does not match it is skipped, as the est line's is.
var signinSummaryHistRe = regexp.MustCompile(`^v=1 hist i=([0-4]) (ver=[0-9]{1,4}(?:\.[0-9]{1,4}){2} home=[0-9]{1,12} create=(?:-|[0-9]{1,12}) switch=(?:-|[0-9]{1,12}) in=(?:-|[0-9]{1,12}) in_vault=(?:-|[0-9]{1,12}) in_lanes=(?:-|[0-9]{1,12}) in_tail=(?:-|[0-9]{1,12}) reown=(?:-|[0-9]{1,12}) grant=(?:-|[0-9]{1,12}) fetched=(?:-|[0-9]{1,12}))$`)

const signinSummaryHistPrefix = "v=1 hist "

// signinSummaryAppsSealKeys are the appsseal line's keys, in the order of its fields.
var signinSummaryAppsSealKeys = []string{"stored", "dormant", "adopted", "carried", "dropped", "published", "lost", "vanished", "guard"}

// signinSummaryMediaSplitKeys are the split group's keys (NWP-20261217-03), in the order of its fields.
var signinSummaryMediaSplitKeys = []string{"split", "bg_files", "bg_bytes", "pre_other_files", "pre_other_bytes"}

// signinSummaryAppend appends this restore's summary line to NOWHERE_SIGNIN_SUMMARY, called once in the restore
// verb's CDC branch, after its `restore:` line. restMs holds healMs, so ms takes it out and heal_ms carries it: a heal
// must count once in the sum the file header states. Every error is ignored: a diagnostic never fails a restore.
func signinSummaryAppend(m chunkManifest, restMs, healMs int64) {
	split, planned := mediaSplitTake() // NWP-20261217-03: this restore's plan, taken by its own line, whatever the scope
	path := os.Getenv("NOWHERE_SIGNIN_SUMMARY")
	if path == "" || !filepath.IsAbs(path) {
		return
	}
	word, ok := signinSummaryScope[os.Getenv("NOWHERE_PHASE")] // a scope word, never a profile name
	if !ok {
		return
	}
	ms := restMs - healMs
	if ms < 0 { // a negative value would make the reader refuse the whole file
		ms = 0
	}
	line := fmt.Sprintf("v=1 scope=%s ms=%d chunks=%d cached=%d fetched=%d heal_ms=%d store_reads=%d cap_calls=%d", word, ms, len(m.Chunks),
		atomic.LoadInt64(&chunkHits), atomic.LoadInt64(&chunkMiss), healMs, atomic.LoadInt64(&traceGetN), atomic.LoadInt64(&traceCapN))
	line += fmt.Sprintf(" fetched_bytes=%d wait_ms=%d write_ms=%d unfetched_pkgs=%d unfetched_bytes=%d unfetched_chunks=%d", // NWP-20261203-09
		atomic.LoadInt64(&restoreFetchedBytes), atomic.LoadInt64(&restoreWaitNs)/1_000_000, atomic.LoadInt64(&restoreWriteNs)/1_000_000,
		atomic.LoadInt64(&restoreUnfetchedPkgs), atomic.LoadInt64(&restoreUnfetchedBytes), atomic.LoadInt64(&restoreUnfetchedChunks))
	if word == "media" {
		if uf, ub, of, ob, indexed := mediaUserShare(m); indexed {
			line += fmt.Sprintf(" user_files=%d user_bytes=%d other_files=%d other_bytes=%d", uf, ub, of, ob)
			if planned {
				s := 0
				if split.split {
					s = 1
				}
				line += fmt.Sprintf(" split=%d bg_files=%d bg_bytes=%d pre_other_files=%d pre_other_bytes=%d", s,
					split.bgFiles, split.bgBytes, split.preOtherFiles, split.preOtherBytes)
			}
		} else {
			line += " indexed=0"
		}
	}
	line += "\n"
	// NWP-20270102-17: the vault restore of this profile's own head records the sign-in estimate its history gives.
	if word == "vault" && os.Getenv("NOWHERE_UNIT_SRC") == "" {
		if lo, hi, n := signinRange(m.SignIns, deviceUnitID()); n > 0 {
			line += fmt.Sprintf("v=1 est lo=%d hi=%d n=%d\n", lo, hi, n)
		}
		line += signinHistLines(m.SignIns, deviceUnitID()) // NWP-20270106-06: this phone's kept sign-ins, newest first
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o600)
	if err != nil {
		return
	}
	_, _ = f.Write([]byte(line))
	_ = f.Close()
}

// signinSummaryStatus renders a sign-in's summary file as the status keys the file header lists.
func signinSummaryStatus(path string) map[string]string {
	unreadable := map[string]string{"signin_summary": "unreadable"}
	f, err := os.Open(path)
	if errors.Is(err, fs.ErrNotExist) {
		return map[string]string{}
	}
	if err != nil {
		return unreadable
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, signinSummaryMaxBytes+1))
	if err != nil || len(b) > signinSummaryMaxBytes {
		return unreadable
	}
	out := map[string]string{}
	if len(b) == 0 {
		return out
	}
	heal := map[string]int64{}  // per scope: a later line of a scope replaces its earlier one, as every other key does
	phase := map[string]int64{} // per word: the reown lines add, a gate phase's later line replaces (signinSummaryOnce)
	procs := map[string]int64{} // per word, as phase; a word with no counted line has no entry (NWP-20261224-10)
	for _, l := range strings.Split(strings.TrimSuffix(string(b), "\n"), "\n") {
		if m := signinSummaryScopeRe.FindStringSubmatch(l); m != nil {
			s := m[1]
			if (s == "media") != (m[15] != "" || m[19] != "") {
				return unreadable // the share extras or indexed=0 belong to, and are required on, the media line only
			}
			if m[20] != "" && m[15] == "" {
				return unreadable // the split group follows the share extras only: never indexed=0, never another scope
			}
			out["signin_"+s+"_ms"], out["signin_"+s+"_chunks"] = m[2], m[3]
			out["signin_"+s+"_cached"], out["signin_"+s+"_fetched"] = m[4], m[5]
			out["signin_"+s+"_store_reads"], out["signin_"+s+"_cap_calls"] = m[7], m[8]
			out["signin_"+s+"_fetched_bytes"] = m[9]
			out["signin_"+s+"_wait_ms"], out["signin_"+s+"_write_ms"] = m[10], m[11]
			out["signin_"+s+"_unfetched_pkgs"], out["signin_"+s+"_unfetched_bytes"] = m[12], m[13]
			out["signin_"+s+"_unfetched_chunks"] = m[14]
			heal[s], _ = strconv.ParseInt(m[6], 10, 64) // at most 12 digits, so it cannot fail
			if s != "media" {
				continue
			}
			// A later media line replaces the earlier one whole, so the keys always describe one line.
			for _, k := range append([]string{"user_files", "user_bytes", "other_files", "other_bytes", "indexed"}, signinSummaryMediaSplitKeys...) {
				delete(out, "signin_media_"+k)
			}
			if m[15] != "" {
				out["signin_media_user_files"], out["signin_media_user_bytes"] = m[15], m[16]
				out["signin_media_other_files"], out["signin_media_other_bytes"] = m[17], m[18]
				out["signin_media_indexed"] = "1"
				if m[20] != "" {
					for i, k := range signinSummaryMediaSplitKeys {
						out["signin_media_"+k] = m[20+i]
					}
				}
			} else {
				out["signin_media_indexed"] = "0"
			}
			continue
		}
		if m := signinSummaryParkedRe.FindStringSubmatch(l); m != nil {
			delete(out, "signin_parked_ce_kib")
			delete(out, "signin_parked_de_kib")
			out["signin_parked_apps"] = m[1]
			if m[4] == "" {
				out["signin_parked_ce_kib"], out["signin_parked_de_kib"] = m[2], m[3]
			}
			continue
		}
		if m := signinSummaryPhaseRe.FindStringSubmatch(l); m != nil {
			n, _ := strconv.ParseInt(m[2], 10, 64) // at most 12 digits, so it cannot fail
			if signinSummaryOnce[m[1]] {
				phase[m[1]] = n
				delete(procs, m[1])
				if m[3] != "" {
					procs[m[1]], _ = strconv.ParseInt(m[3], 10, 64) // at most 12 digits, so it cannot fail
				}
				continue
			}
			phase[m[1]] += n
			if m[3] != "" {
				pn, _ := strconv.ParseInt(m[3], 10, 64) // at most 12 digits, so it cannot fail
				procs[m[1]] += pn
			}
			continue
		}
		if m := signinSummaryAppsIndexRe.FindStringSubmatch(l); m != nil {
			out["signin_apps_index_pkgs"] = m[1]
			continue
		}
		if m := signinSummaryAppsSealRe.FindStringSubmatch(l); m != nil {
			for i, k := range signinSummaryAppsSealKeys {
				out["lastseal_apps_"+k] = m[i+1]
			}
			continue
		}
		if m := signinSummaryRecBaseRe.FindStringSubmatch(l); m != nil { // NWP-20261217-05
			out["signin_recbase_call_rows"], out["signin_recbase_call_dup"] = m[1], m[2]
			out["signin_recbase_call_field_bytes"], out["signin_recbase_call_table_bytes"] = m[3], m[4]
			continue
		}
		if m := signinSummaryRecSmsRe.FindStringSubmatch(l); m != nil { // NWP-20261224-02
			out["signin_recbase_sms_rows"], out["signin_recbase_sms_dup"] = m[1], m[2]
			out["signin_recbase_sms_field_bytes"], out["signin_recbase_sms_table_bytes"] = m[3], m[4]
			continue
		}
		if m := signinSummaryRecMmsRe.FindStringSubmatch(l); m != nil {
			out["signin_recbase_mms_rows"], out["signin_recbase_mms_dup"] = m[1], m[2]
			out["signin_recbase_mms_field_bytes"], out["signin_recbase_mms_media"] = m[3], m[4]
			out["signin_recbase_mms_table_bytes"] = m[5]
			if m[6] != "" { // NWP-20270103-01: the part-bytes tail
				out["signin_recbase_mms_media_msgs"], out["signin_recbase_mms_part_files"] = m[6], m[7]
				out["signin_recbase_mms_part_bytes"], out["signin_recbase_mms_part_max"] = m[8], m[9]
			}
			continue
		}
		if m := signinSummaryRecContactRe.FindStringSubmatch(l); m != nil { // NWP-20261225-06
			for i, k := range signinSummaryRecContactKeys {
				out["signin_recbase_contact_"+k] = m[i+1]
			}
			continue
		}
		if m := signinSummaryRecEventRe.FindStringSubmatch(l); m != nil { // NWP-20261225-08
			for i, k := range signinSummaryRecEventKeys {
				out["signin_recbase_event_"+k] = m[i+1]
			}
			continue
		}
		if m := signinSummaryMemRe.FindStringSubmatch(l); m != nil { // NWP-20261218-11
			out["signin_mem_"+m[1]+"_avail_kib"], out["signin_mem_"+m[1]+"_swap_used_kib"] = m[2], m[3]
			continue
		}
		if m := signinSummaryMemHWMRe.FindStringSubmatch(l); m != nil {
			out["signin_mem_daemon_hwm_kib"] = m[1]
			continue
		}
		if m := signinSummaryEstRe.FindStringSubmatch(l); m != nil { // NWP-20270102-17
			out["signin_est_lo_ms"], out["signin_est_hi_ms"], out["signin_est_n"] = m[1], m[2], m[3]
			continue
		}
		if l == strings.TrimSpace(signinSummaryEstPrefix) || strings.HasPrefix(l, signinSummaryEstPrefix) {
			continue // a malformed or truncated estimate is skipped, never the whole file
		}
		if m := signinSummaryHistRe.FindStringSubmatch(l); m != nil { // NWP-20270106-06
			out["signin_hist_"+m[1]] = m[2]
			continue
		}
		if l == strings.TrimSpace(signinSummaryHistPrefix) || strings.HasPrefix(l, signinSummaryHistPrefix) {
			continue // likewise
		}
		return unreadable
	}
	if len(heal) > 0 {
		var sum int64
		for _, n := range heal {
			sum += n
		}
		out["signin_heal_ms"] = strconv.FormatInt(sum, 10)
	}
	for w, n := range phase {
		out["signin_"+w+"_ms"] = strconv.FormatInt(n, 10)
	}
	for w, n := range procs {
		out["signin_"+w+"_procs"] = strconv.FormatInt(n, 10)
	}
	return out
}

// mergeSigninSummary adds the summary of the session's own sign-in (uid) to an in-session report's status, after
// buildIssueReportWith (so outside its size trim: about 6.5 KiB of key and value text at most, 6588 bytes as
// TestSigninSummaryWidestFits measures, the widest file's 167 keys, eighteen of them procs keys; NWP-20261224-10,
// NWP-20261226-10 adds the six in_vault, in_lanes and in_tail keys, NWP-20261228-13 the sixteen tail_<step> keys,
// NWP-20270102-17 the three signin_est keys, NWP-20270103-01 the four signin_recbase_mms_ part-bytes keys, and
// NWP-20270106-06 the five signin_hist_<i> keys, 1145 bytes).
// It deletes every caller-sent signin_* and lastseal_apps_* key first, so only this file can set one. Never at device
// scope: a gate report carries no sign-in's numbers. A caller-sent signin_hist_<i> is deleted at device scope too, so no
// gate report holds one.
func mergeSigninSummary(status map[string]string, uid string, deviceScope bool) {
	for sent := range status { // NWP-20270106-06: before the return below, so at every scope
		if strings.HasPrefix(sent, "signin_hist_") {
			delete(status, sent)
		}
	}
	if deviceScope || status == nil || uid == "" || strings.Trim(uid, "0123456789") != "" {
		return
	}
	for k := range status {
		if strings.HasPrefix(k, "signin_") || strings.HasPrefix(k, "lastseal_apps_") {
			delete(status, k)
		}
	}
	for k, v := range signinSummaryStatus(filepath.Join(loginStateDir(), signinSummaryPrefix+uid)) {
		status[k] = v
	}
}
