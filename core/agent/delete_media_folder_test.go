package main

import (
	"bufio"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

// NWP-20261218-14 (h51 #4): DELETE-MEDIA-FOLDER lists a folder's #media files with their parked and unsaved marks;
// apply hands the confirmed set to mediad, which tombstones the untouched stubs and unlinks the unchanged restored
// files. The tests run both halves: the login daemon's handler and mediad's deleteMediaWork, polled by a goroutine
// over a real mediaServer. The overlay over Download is a symlink to its hidden directory, so the daemon's stat and
// mediad's real path see the same files. None may run in parallel (package seams).

// dmfMT is the saved modification time of every restored file the fixtures write.
var dmfMT = time.Date(2026, 11, 1, 9, 30, 0, 123456789, time.UTC)

// dmfKey is the fixtures' #media key: the saved chunks of the restored files are sealed with it (dmfSetup).
var dmfKey = []byte("dmf-media-key-0123456789abcdef01")

// dmfManifest is the fixtures' #media head. The chunk hashes of real.txt and root.txt are filled in by dmfSetup from
// the files it writes, sealed by the seal's own path (dmfSealedHashes), so their content is the saved content.
func dmfManifest() chunkManifest {
	mt := dmfMT.UnixNano()
	return chunkManifest{
		Version: 2,
		Chunks:  []string{"", "e3", "e4", "", "e6"},
		Sizes:   []int64{42, 5, 6, 7, 8},
		EssIdx:  true,
		Ess: map[string]essRegion{
			"Download/real.txt":      {S: 0, E: 1, Size: 30, MT: mt, Mode: 0o600}, // on the phone, unchanged since the save
			"Download/edited.txt":    {S: 1, E: 2, Size: 4, MT: mt},               // on the phone, its time moved: changed
			"Download/notlanded.txt": {S: 2, E: 3, Size: 6, MT: mt},               // only in the store: not on the phone
			"root.txt":               {S: 3, E: 4, Size: 3, MT: mt, Mode: 0o600},  // outside every folder, unchanged
			"Download/notime.txt":    {S: 4, E: 5, Size: 2},                       // no saved time: not provably unchanged
		},
		Deferred: map[string]deferredFile{
			"Download/a.bin":                     {Chunks: []string{"c1"}, Sz: []int64{100}, Size: 90},
			"Download/sub/b.bin":                 {Chunks: []string{"c2"}, Sz: []int64{50, 7}, Size: 50},
			"Download/touched.bin":               {Chunks: []string{"c3"}, Sz: []int64{1000}, Size: 999},
			"Download/.nowhere-odhold/pkg/c.bin": {Chunks: []string{"c4"}, Sz: []int64{2000}, Size: 1999},
			"Downloads/d.bin":                    {Chunks: []string{"c5"}, Sz: []int64{3}, Size: 3},
			"Pictures/e.jpg":                     {Chunks: []string{"c6"}, Sz: []int64{4}, Size: 4},
			"root.bin":                           {Chunks: []string{"c7"}, Sz: []int64{5}, Size: 5},
			"Android/data/p/f":                   {Chunks: []string{"c8"}, Sz: []int64{6}, Size: 6},
		},
	}
}

type dmfEnv struct {
	dest, root, media, hidden, cache string
	session                          string // the session tag mediad serves (deleteMediaSessionTag)
	m                                chunkManifest
	srv                              *mediaServer
	unders                           map[string]string
}

// dmfSetup makes a session (uid 10) whose Download is overlaid (a symlink to its hidden directory), the restored
// files on disk, and a tombstone for Download/touched.bin (an app rewrote it after the save). The stubs are not on
// disk: mediad serves them.
func dmfSetup(t *testing.T, profile string, m chunkManifest, ok bool) *dmfEnv {
	t.Helper()
	e := &dmfEnv{dest: t.TempDir(), root: t.TempDir(), m: m}
	t.Setenv("NOWHERE_STATE", e.dest)
	resetAbandoned(t, nil)
	if err := os.WriteFile(filepath.Join(e.dest, ".roamsession"), []byte(profile+"\npass-"+profile+"\n10\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	oldM, oldR, oldW, oldH := deleteMediaManifestOf, deleteMediaRoot, deleteMediaWait, deleteMediaBeforeFinal
	oldP, oldS, oldL, oldK := deleteMediaPendingOf, deleteMediaLease, mediaBgLander.Load(), deleteMediaKeyOf
	deleteMediaManifestOf = func(base, p, pass string, se []byte) (chunkManifest, bool) { return m, ok }
	deleteMediaKeyOf = func(base, p, pass string, se []byte) []byte { return dmfKey }
	deleteMediaPendingOf = func(base, p, pass string, se []byte) map[string]bool { return nil } // no split
	deleteMediaRoot = e.root
	deleteMediaWait = 5 * time.Second
	mediaBgLander.Store(nil)
	t.Cleanup(func() {
		deleteMediaManifestOf, deleteMediaRoot, deleteMediaWait, deleteMediaBeforeFinal = oldM, oldR, oldW, oldH
		deleteMediaPendingOf, deleteMediaLease, deleteMediaKeyOf = oldP, oldS, oldK
		mediaBgLander.Store(oldL)
	})
	e.media = filepath.Join(e.root, "data", "media", "10")
	e.hidden = filepath.Join(e.root, "under", "Download")
	for _, d := range []string{e.media, e.hidden} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink(e.hidden, filepath.Join(e.media, "Download")); err != nil {
		t.Fatal(err)
	}
	e.unders = map[string]string{filepath.Join(e.media, "Download"): e.hidden}
	for rel, r := range m.Ess {
		if rel == "Download/notlanded.txt" {
			continue
		}
		mt := dmfMT
		if rel == "Download/edited.txt" {
			mt = mt.Add(time.Second)
		}
		e.writeLocal(t, rel, int(r.Size), mt)
		if rel == "Download/real.txt" || rel == "root.txt" {
			hs := dmfSealedHashes(t, filepath.Join(e.media, filepath.FromSlash(rel)), rel, m.Version)
			if len(hs) != r.E-r.S {
				t.Fatalf("%s seals to %d chunk(s), the fixture region holds %d", rel, len(hs), r.E-r.S)
			}
			copy(m.Chunks[r.S:r.E], hs)
		}
	}
	e.m = m
	e.cache = deleteMediaExtCache("10")
	if err := os.MkdirAll(e.cache, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(e.cache, ".deleted"), []byte("Download/touched.bin\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	e.srv = newMediaServer("s3", dmfKey, m, e.cache)
	e.session = deleteMediaSessionTag(profile, "pass-"+profile, "10")
	return e
}

// dmfSealedHashes is the chunk hashes the seal stores for the file at p as rel: writeEntryTar's entry split by
// cdcSplit, each chunk packed and sealed with dmfKey and hashed as sealChunk does. It does not call the code under test.
func dmfSealedHashes(t *testing.T, p, rel string, version int) []string {
	t.Helper()
	fi, err := os.Lstat(p)
	if err != nil {
		t.Fatal(err)
	}
	pr, pw := io.Pipe()
	go func() { pw.CloseWithError(writeEntryTar(pw, p, fi, rel)) }()
	var hs []string
	cdcSplit(pr, func(c []byte) {
		h := sha256.Sum256(seal(dmfKey, packChunk(c, version >= 2)))
		hs = append(hs, hex.EncodeToString(h[:]))
	})
	return hs
}

// work runs one deleteMediaWork pass with the fixtures' key.
func (e *dmfEnv) work() bool {
	return deleteMediaWork(e.dest, e.media, e.session, e.srv, e.unders, func() []byte { return dmfKey })
}

// writeLocal puts a restored file on disk at rel with size bytes and modification time mt.
func (e *dmfEnv) writeLocal(t *testing.T, rel string, size int, mt time.Time) {
	t.Helper()
	p := filepath.Join(e.media, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(p), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, make([]byte, size), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(p, mt, mt); err != nil {
		t.Fatal(err)
	}
}

// mediad runs mediad's half: a goroutine polls deleteMediaWork until the test ends.
func (e *dmfEnv) mediad(t *testing.T) {
	stop, done := make(chan struct{}), make(chan struct{})
	go func() {
		defer close(done)
		for {
			select {
			case <-stop:
				return
			default:
			}
			e.work()
			time.Sleep(5 * time.Millisecond)
		}
	}()
	t.Cleanup(func() { close(stop); <-done })
}

func (e *dmfEnv) exists(rel string) bool {
	_, err := os.Lstat(filepath.Join(e.media, filepath.FromSlash(rel)))
	return err == nil
}

// dmfDrive sends the request lines and returns the whole reply after the handler returned.
func dmfDrive(t *testing.T, dest string, lines ...string) string {
	t.Helper()
	client, server := net.Pipe()
	done := make(chan struct{})
	go func() {
		defer close(done)
		defer server.Close()
		handleDeleteMediaFolder(server, bufio.NewReader(server), dest)
	}()
	go client.Write([]byte(strings.Join(lines, "\n") + "\n"))
	client.SetReadDeadline(time.Now().Add(20 * time.Second))
	var sb strings.Builder
	br := bufio.NewReader(client)
	for {
		l, err := br.ReadString('\n')
		sb.WriteString(l)
		if err != nil {
			break
		}
	}
	client.Close()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("handleDeleteMediaFolder did not return")
	}
	return sb.String()
}

// dmfQuery parses a query reply into token and rel -> "bytes parked unsaved".
func dmfQuery(t *testing.T, reply string) (string, map[string]string) {
	t.Helper()
	ls := strings.Split(strings.TrimRight(reply, "\n"), "\n")
	h := strings.Fields(ls[0])
	if len(h) != 3 || h[0] != "OK" || len(h[1]) != 64 {
		t.Fatalf("query header = %q", ls[0])
	}
	rows := map[string]string{}
	for _, l := range ls[1:] {
		f := strings.SplitN(l, " ", 2)
		rel, err := hex.DecodeString(f[0])
		if err != nil || len(f) != 2 {
			t.Fatalf("bad row %q", l)
		}
		rows[string(rel)] = f[1]
	}
	if h[2] != strconv.Itoa(len(rows)) {
		t.Fatalf("count %s, rows %d", h[2], len(rows))
	}
	return h[1], rows
}

func TestDeleteMediaFolderQuery(t *testing.T) {
	e := dmfSetup(t, "dmf-query", dmfManifest(), true)
	_, rows := dmfQuery(t, dmfDrive(t, e.dest, "query", "Download"))
	want := map[string]string{
		"Download/a.bin":                     "100 0 0",
		"Download/sub/b.bin":                 "57 0 0",
		"Download/touched.bin":               "1000 0 1", // changed since the save -> unsaved
		"Download/.nowhere-odhold/pkg/c.bin": "2000 1 0", // parked data waiting for its install
		"Download/real.txt":                  "42 0 0",   // restored and unchanged: eligible
		"Download/edited.txt":                "5 0 1",    // restored, its time moved: changed
		"Download/notlanded.txt":             "6 0 1",    // not on the phone and not pending: removed since the save
		"Download/notime.txt":                "8 0 1",    // no saved time: not provably unchanged
	}
	if len(rows) != len(want) {
		t.Errorf("rows = %v, want %v", rows, want)
	}
	for rel, w := range want {
		if rows[rel] != w {
			t.Errorf("row %q = %q, want %q", rel, rows[rel], w)
		}
	}
	_, root := dmfQuery(t, dmfDrive(t, e.dest, "query", ""))
	if len(root) != 2 || root["root.bin"] != "5 0 0" || root["root.txt"] != "7 0 0" {
		t.Errorf("outside-folders rows = %v, want only root.bin and root.txt", root)
	}
	if !e.exists("Download/real.txt") || e.srv.isDeleted("Download/a.bin") {
		t.Error("a query deleted something")
	}
}

func TestDeleteMediaFolderApply(t *testing.T) {
	e := dmfSetup(t, "dmf-apply", dmfManifest(), true)
	e.mediad(t)
	tok, _ := dmfQuery(t, dmfDrive(t, e.dest, "query", "Download"))
	if got := dmfDrive(t, e.dest, "apply", "Download", tok); got != "OK 3 0 0\n" {
		t.Errorf("apply = %q, want OK 3 0 0", got)
	}
	tomb := loadTombstones(e.cache)
	for _, rel := range []string{"Download/a.bin", "Download/sub/b.bin"} {
		if !tomb[rel] || !e.srv.isDeleted(rel) {
			t.Errorf("stub %s has no deletion record", rel)
		}
	}
	if e.exists("Download/real.txt") {
		t.Error("the unchanged restored file is still on the phone")
	}
	for _, rel := range []string{"Download/edited.txt", "Download/notime.txt", "root.txt"} {
		if !e.exists(rel) {
			t.Errorf("%s was removed", rel)
		}
	}
	for _, rel := range []string{"Download/.nowhere-odhold/pkg/c.bin", "Downloads/d.bin", "root.bin", "Pictures/e.jpg"} {
		if tomb[rel] {
			t.Errorf("%s was tombstoned", rel)
		}
	}
	if _, err := os.Stat(filepath.Join(e.dest, deleteMediaReqFile)); !os.IsNotExist(err) {
		t.Error("the request file was left behind")
	}
	_, root := dmfQuery(t, dmfDrive(t, e.dest, "query", ""))
	tok2, _ := dmfQuery(t, dmfDrive(t, e.dest, "query", ""))
	if len(root) != 2 {
		t.Fatalf("root rows = %v", root)
	}
	if got := dmfDrive(t, e.dest, "apply", "", tok2); got != "OK 1 1 0\n" {
		// root.bin is not under an overlay here, so mediad cannot serve it and skips it; root.txt is unlinked.
		t.Errorf("outside-folders apply = %q, want OK 1 1 0", got)
	}
	if e.exists("root.txt") || !e.exists("Download/edited.txt") {
		t.Error("the outside-folders row deleted the wrong files")
	}
}

// A write that lands at a stub's name just before mediad's tombstone is kept on disk and counted skipped.
func TestDeleteMediaFolderStubRaceKeepsWrite(t *testing.T) {
	e := dmfSetup(t, "dmf-stubrace", dmfManifest(), true)
	e.mediad(t)
	deleteMediaBeforeFinal = func(kind byte, real string) {
		if kind == deleteKindStub && strings.HasSuffix(real, "a.bin") {
			os.WriteFile(real, []byte("new map"), 0o600)
		}
	}
	tok, _ := dmfQuery(t, dmfDrive(t, e.dest, "query", "Download"))
	if got := dmfDrive(t, e.dest, "apply", "Download", tok); got != "OK 2 1 0\n" {
		t.Errorf("apply = %q, want OK 2 1 0", got)
	}
	if b, err := os.ReadFile(filepath.Join(e.hidden, "a.bin")); err != nil || string(b) != "new map" {
		t.Errorf("the write that landed during the delete is gone: %q, %v", b, err)
	}
}

// A real file already at a stub's name (a write-back) is never touched: skipped before any tombstone.
func TestDeleteMediaFolderStubWithRealFileSkipped(t *testing.T) {
	e := dmfSetup(t, "dmf-stubreal", dmfManifest(), true)
	e.mediad(t)
	tok, _ := dmfQuery(t, dmfDrive(t, e.dest, "query", "Download"))
	os.MkdirAll(filepath.Join(e.hidden, "sub"), 0o700)
	os.WriteFile(filepath.Join(e.hidden, "sub", "b.bin"), []byte("written"), 0o600)
	if got := dmfDrive(t, e.dest, "apply", "Download", tok); got != "OK 2 1 0\n" {
		t.Errorf("apply = %q, want OK 2 1 0", got)
	}
	if e.srv.isDeleted("Download/sub/b.bin") {
		t.Error("a stub with a real file at its name was tombstoned")
	}
	if b, _ := os.ReadFile(filepath.Join(e.hidden, "sub", "b.bin")); string(b) != "written" {
		t.Error("the real file at a stub's name was changed")
	}
}

// RF-003: an open that starts after mediad's lease was granted (by the only name left, the aside one) breaks the lease;
// mediad reads the lease again just before the unlink, so the file goes back to its name, unchanged, and is skipped.
func TestDeleteMediaFolderLocalRaceKeepsWrite(t *testing.T) {
	e := dmfSetup(t, "dmf-localrace", dmfManifest(), true)
	e.mediad(t)
	var openErr error
	deleteMediaBeforeFinal = func(kind byte, real string) {
		if kind == deleteKindLocal {
			// O_NONBLOCK: a blocking open would wait out the lease break; this one starts the break and returns.
			f, err := os.OpenFile(real, os.O_WRONLY|syscall.O_NONBLOCK, 0)
			if err == nil {
				f.Close()
			}
			openErr = err
		}
	}
	tok, _ := dmfQuery(t, dmfDrive(t, e.dest, "query", "Download"))
	if got := dmfDrive(t, e.dest, "apply", "Download", tok); got != "OK 2 1 0\n" {
		t.Errorf("apply = %q, want OK 2 1 0", got)
	}
	if !errors.Is(openErr, syscall.EWOULDBLOCK) {
		t.Errorf("the racing open = %v, want EWOULDBLOCK (mediad held no write lease)", openErr)
	}
	fi, err := os.Stat(filepath.Join(e.hidden, "real.txt"))
	if err != nil || fi.Size() != 30 {
		t.Errorf("the restored file a racing open reached is not back at its name: %v", err)
	}
	des, _ := os.ReadDir(e.hidden)
	for _, de := range des {
		if strings.HasPrefix(de.Name(), ".nowhere-delete-") {
			t.Errorf("aside file left behind: %s", de.Name())
		}
	}
}

func TestDeleteMediaFolderStalePlan(t *testing.T) {
	e := dmfSetup(t, "dmf-stale", dmfManifest(), true)
	e.mediad(t)
	tok, _ := dmfQuery(t, dmfDrive(t, e.dest, "query", "Download"))
	// A file touched between the confirmation and apply changes the plan: nothing is deleted.
	os.WriteFile(filepath.Join(e.cache, ".deleted"), []byte("Download/touched.bin\nDownload/a.bin\n"), 0o600)
	if got := dmfDrive(t, e.dest, "apply", "Download", tok); got != "ERR-PLAN\n" {
		t.Errorf("apply = %q, want ERR-PLAN", got)
	}
	if got := dmfDrive(t, e.dest, "apply", "Download", strings.Repeat("0", 64)); got != "ERR-PLAN\n" {
		t.Errorf("forged token apply = %q, want ERR-PLAN", got)
	}
	if !e.exists("Download/real.txt") || e.srv.isDeleted("Download/sub/b.bin") {
		t.Error("a stale plan deleted something")
	}
}

// No mediad: ERR-WORKER, and the request it never took is removed, so it cannot run later unconfirmed.
func TestDeleteMediaFolderNoWorker(t *testing.T) {
	e := dmfSetup(t, "dmf-noworker", dmfManifest(), true)
	deleteMediaWait = 100 * time.Millisecond
	tok, _ := dmfQuery(t, dmfDrive(t, e.dest, "query", "Download"))
	if got := dmfDrive(t, e.dest, "apply", "Download", tok); got != "ERR-WORKER\n" {
		t.Errorf("apply = %q, want ERR-WORKER", got)
	}
	if e.work() {
		t.Error("a request was left for mediad after the daemon gave up")
	}
	if !e.exists("Download/real.txt") {
		t.Error("deleted without a worker")
	}
}

// mediad refuses a request line it would not have planned: parked, Android/, or escaping the media root.
func TestDeleteMediaFolderWorkerRefusesBadLines(t *testing.T) {
	e := dmfSetup(t, "dmf-badlines", dmfManifest(), true)
	hx := func(s string) string { return hex.EncodeToString([]byte(s)) }
	mt := strconv.FormatInt(dmfMT.UnixNano(), 10)
	req := deleteMediaReqHead + " " + strings.Repeat("a", 64) + " 2 " + e.session + "\n" +
		"s " + hx("Download/.nowhere-odhold/pkg/c.bin") + " 1999 0\n" +
		"s " + hx("Android/data/p/f") + " 6 0\n" +
		"l " + hx("../escape.txt") + " 3 " + mt + " " + strings.Repeat("b", 64) + "\n"
	os.WriteFile(filepath.Join(e.dest, deleteMediaReqFile), []byte(req), 0o600)
	if !e.work() {
		t.Fatal("request not taken")
	}
	b, _ := os.ReadFile(filepath.Join(e.dest, deleteMediaResFile))
	if got := strings.TrimSpace(string(b)); got != strings.Repeat("a", 64)+" 0 0 3" {
		t.Errorf("result = %q, want 0 0 3", got)
	}
	if e.srv.isDeleted("Download/.nowhere-odhold/pkg/c.bin") {
		t.Error("parked data was tombstoned")
	}
}

func TestDeleteMediaFolderRefusals(t *testing.T) {
	for _, c := range []struct {
		name  string
		lines []string
		ok    bool
		want  string
	}{
		{"bad mode", []string{"wipe", "Download"}, true, "ERR-MODE\n"},
		{"bad folder", []string{"query", ".."}, true, "ERR-FOLDER\n"},
		{"android", []string{"query", "Android"}, true, "ERR-FOLDER\n"},
		{"head unread", []string{"query", "Download"}, false, "ERR-HEAD\n"},
	} {
		t.Run(c.name, func(t *testing.T) {
			e := dmfSetup(t, "dmf-refuse-"+strings.ReplaceAll(c.name, " ", "-"), dmfManifest(), c.ok)
			if got := dmfDrive(t, e.dest, c.lines...); got != c.want {
				t.Errorf("reply = %q, want %q", got, c.want)
			}
		})
	}
	t.Run("limit", func(t *testing.T) {
		m := dmfManifest()
		for i := 0; i <= deleteMediaMaxCandidates; i++ {
			m.Deferred["Big/f"+strconv.Itoa(i)] = deferredFile{Sz: []int64{1}}
		}
		e := &dmfEnv{dest: t.TempDir()}
		t.Setenv("NOWHERE_STATE", e.dest)
		resetAbandoned(t, nil)
		os.WriteFile(filepath.Join(e.dest, ".roamsession"), []byte("dmf-limit\npass\n10\n"), 0o600)
		old, oldR := deleteMediaManifestOf, deleteMediaRoot
		deleteMediaManifestOf = func(base, p, pass string, se []byte) (chunkManifest, bool) { return m, true }
		deleteMediaRoot = t.TempDir()
		defer func() { deleteMediaManifestOf, deleteMediaRoot = old, oldR }()
		if got := dmfDrive(t, e.dest, "query", "Big"); got != "ERR-LIMIT\n" {
			t.Errorf("reply = %q, want ERR-LIMIT", got)
		}
	})
	t.Run("no session", func(t *testing.T) {
		e := dmfSetup(t, "dmf-refuse-none", dmfManifest(), true)
		os.Remove(filepath.Join(e.dest, ".roamsession"))
		if got := dmfDrive(t, e.dest, "query", "Download"); got != "NONE\n" {
			t.Errorf("reply = %q, want NONE", got)
		}
	})
}

// Both halves log counts only. Captured over the real delete path: the daemon's handler and mediad's deleteMediaWork.
func TestDeleteMediaFolderLogNamesNoFile(t *testing.T) {
	m := dmfManifest()
	m.Deferred["Download/SecretTrip.jpg"] = deferredFile{Sz: []int64{9}, Size: 9}
	e := dmfSetup(t, "dmf-log", m, true)
	e.mediad(t)
	var tok string
	out := captureStderr(t, func() {
		tok, _ = dmfQuery(t, dmfDrive(t, e.dest, "query", "Download"))
		dmfDrive(t, e.dest, "apply", "Download", tok)
	})
	if !strings.Contains(out, "delete-media-folder: apply, 9 candidate(s), 4 deleted, 0 skipped, 0 failed, reply OK") {
		t.Errorf("no apply count line in stderr: %q", out)
	}
	if !strings.Contains(out, "mediad: delete-media-folder: 4 deleted, 0 skipped, 0 failed") {
		t.Errorf("no mediad count line in stderr: %q", out)
	}
	for _, w := range []string{"Download", "SecretTrip", "real.txt", "a.bin"} {
		if strings.Contains(out, w) {
			t.Errorf("stderr names %q: %q", w, out)
		}
	}
	if !e.srv.isDeleted("Download/SecretTrip.jpg") {
		t.Error("the stub was not deleted, so the log test proved nothing")
	}
}

// dmfPendingLander makes the session's after-gate evidence say Download/notlanded.txt has not landed yet, and starts a
// lander (not running landBackground) whose roster is in the session's receipts directory.
func dmfPendingLander(t *testing.T, e *dmfEnv) *bgLander {
	t.Helper()
	deleteMediaPendingOf = func(base, p, pass string, se []byte) map[string]bool {
		return map[string]bool{"Download/notlanded.txt": true}
	}
	l := newBgLander(e.dest, e.media, e.unders, e.m, &mediaServer{})
	l.ref, l.dk = "dmfref", []byte("dmf-dk-0123456789abcdef0123456789")
	mediaBgLander.Store(l)
	return l
}

// RF-002: a saved file the after-gate restore has not landed is only in the store, so it is eligible; apply records it
// in the landed roster (the seal then drops it as a deletion) and tells the lander never to land it.
func TestDeleteMediaFolderPendingDeleted(t *testing.T) {
	e := dmfSetup(t, "dmf-pending", dmfManifest(), true)
	l := dmfPendingLander(t, e)
	e.mediad(t)
	tok, rows := dmfQuery(t, dmfDrive(t, e.dest, "query", "Download"))
	if rows["Download/notlanded.txt"] != "6 0 0" {
		t.Fatalf("pending row = %q, want eligible \"6 0 0\"", rows["Download/notlanded.txt"])
	}
	if got := dmfDrive(t, e.dest, "apply", "Download", tok); got != "OK 4 0 0\n" {
		t.Errorf("apply = %q, want OK 4 0 0 (two stubs, real.txt, notlanded.txt)", got)
	}
	if !loadLandedRoster(l.ref, l.dk)("Download/notlanded.txt") {
		t.Error("the pending file has no deletion record in the landed roster")
	}
	if !l.isDropped("Download/notlanded.txt") {
		t.Error("the lander was not told to leave the deleted file unlanded")
	}
	if e.exists("Download/notlanded.txt") {
		t.Error("a file appeared at the deleted pending file's path")
	}
}

// RF-002: a pending file an app wrote meanwhile is not deleted: the plan changes (it is now a changed local file).
func TestDeleteMediaFolderPendingWrittenKept(t *testing.T) {
	e := dmfSetup(t, "dmf-pendwrite", dmfManifest(), true)
	l := dmfPendingLander(t, e)
	if got := l.dropPending("Download/real.txt"); got != deleteSkipped {
		t.Errorf("dropPending of a file on the phone = %d, want skipped", got)
	}
	if loadLandedRoster(l.ref, l.dk)("Download/real.txt") || l.isDropped("Download/real.txt") {
		t.Error("a file on the phone was recorded as deleted")
	}
	l.Stop()
	if got := l.dropPending("Download/notlanded.txt"); got != deleteSkipped {
		t.Errorf("dropPending after Stop = %d, want skipped", got)
	}
}

// RF-002: the lander never fetches or writes a rel Delete from store took.
func TestDeleteMediaFolderLanderSkipsDropped(t *testing.T) {
	dest := t.TempDir()
	m := chunkManifest{Chunks: []string{"x"}, Sizes: []int64{1}, EssIdx: true,
		Ess: map[string]essRegion{"Download/notlanded.txt": {S: 0, E: 1, Size: 1}}}
	fetched := 0
	c := landBackground(landerInput{dest: dest, all: true,
		dropped: func(rel string) bool { return rel == "Download/notlanded.txt" },
		fetch: func(string, []byte, chunkManifest, essRegion) ([]byte, error) {
			fetched++
			return nil, os.ErrInvalid
		}}, m)
	if fetched != 0 || c.landed != 0 || c.pending != 0 {
		t.Errorf("fetched %d, counts %+v: want no fetch and nothing pending", fetched, c)
	}
	if _, err := os.Lstat(filepath.Join(dest, "Download", "notlanded.txt")); err == nil {
		t.Error("the dropped rel was landed")
	}
}

// RF-003: a restored file some process holds open (a writer that opened it before the delete) is never unlinked: it
// goes back to its name and counts skipped (the kernel refuses mediad's lease), and a write through that descriptor
// afterwards is kept.
func TestDeleteMediaFolderOpenFileKept(t *testing.T) {
	e := dmfSetup(t, "dmf-openfile", dmfManifest(), true)
	e.mediad(t)
	f, err := os.OpenFile(filepath.Join(e.hidden, "real.txt"), os.O_RDWR, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	tok, _ := dmfQuery(t, dmfDrive(t, e.dest, "query", "Download"))
	if got := dmfDrive(t, e.dest, "apply", "Download", tok); got != "OK 2 1 0\n" {
		t.Errorf("apply = %q, want OK 2 1 0 (real.txt held open)", got)
	}
	if _, err := f.WriteAt([]byte("late"), 30); err != nil {
		t.Fatal(err)
	}
	fi, err := os.Stat(filepath.Join(e.hidden, "real.txt"))
	if err != nil || fi.Size() != 34 {
		t.Errorf("the held file or its late write is gone: %v", err)
	}
}

// RF-003: no lease, no unlink: a refused lease deletes no restored file.
func TestDeleteMediaFolderLeaseRefusedKeepsAll(t *testing.T) {
	e := dmfSetup(t, "dmf-noleasel", dmfManifest(), true)
	deleteMediaLease = func(int, uint32) error { return syscall.EAGAIN }
	e.mediad(t)
	tok, _ := dmfQuery(t, dmfDrive(t, e.dest, "query", "Download"))
	if got := dmfDrive(t, e.dest, "apply", "Download", tok); got != "OK 2 1 0\n" {
		t.Errorf("apply = %q, want OK 2 1 0", got)
	}
	if !e.exists("Download/real.txt") {
		t.Error("a restored file was deleted without a write lease")
	}
}

// RF-003: a restored file some process has mapped (its descriptor already closed) is never unlinked: the mapping
// still holds an open of the file, so the kernel refuses the lease.
func TestDeleteMediaFolderMappedFileKept(t *testing.T) {
	e := dmfSetup(t, "dmf-mapped", dmfManifest(), true)
	e.mediad(t)
	f, err := os.Open(filepath.Join(e.hidden, "real.txt"))
	if err != nil {
		t.Fatal(err)
	}
	b, err := syscall.Mmap(int(f.Fd()), 0, 30, syscall.PROT_READ, syscall.MAP_SHARED)
	f.Close()
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Munmap(b)
	tok, _ := dmfQuery(t, dmfDrive(t, e.dest, "query", "Download"))
	if got := dmfDrive(t, e.dest, "apply", "Download", tok); got != "OK 2 1 0\n" {
		t.Errorf("apply = %q, want OK 2 1 0 (real.txt mapped)", got)
	}
	if !e.exists("Download/real.txt") {
		t.Error("a mapped restored file was deleted")
	}
}

// RF-003: the real lease: granted on a file nobody else holds, refused while another descriptor of it is open.
func TestDeleteMediaFolderLeaseRule(t *testing.T) {
	p := filepath.Join(t.TempDir(), "f")
	if err := os.WriteFile(p, []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	try := func() error {
		var err error
		deleteMediaOnLockedThread(func() {
			fd, oerr := syscall.Open(p, syscall.O_RDONLY|syscall.O_NONBLOCK, 0)
			if oerr != nil {
				err = oerr
				return
			}
			defer syscall.Close(fd)
			err = deleteMediaLease(fd, uint32(os.Getuid()))
		})
		return err
	}
	if err := try(); err != nil {
		t.Fatalf("lease on an unheld file = %v, want granted", err)
	}
	f, err := os.OpenFile(p, os.O_RDWR, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if err := try(); !errors.Is(err, syscall.EAGAIN) {
		t.Errorf("lease while a writer holds the file = %v, want EAGAIN", err)
	}
}

// RF-006: a plan with nothing eligible needs no worker; a mediad with the #media scope keeps its worker even with no
// mount and no background restore.
func TestDeleteMediaFolderWorkerWithoutOverlays(t *testing.T) {
	m := dmfManifest()
	m.Deferred = nil
	e := dmfSetup(t, "dmf-nooverlay", m, true)
	deleteMediaWait = 100 * time.Millisecond
	tok, _ := dmfQuery(t, dmfDrive(t, e.dest, "query", "Pictures"))
	if got := dmfDrive(t, e.dest, "apply", "Pictures", tok); got != "OK 0 0 0\n" {
		t.Errorf("empty-plan apply = %q, want OK 0 0 0 with no worker", got)
	}
	// A profile whose media all restored inline: no #media server, no overlay. The worker still deletes its files.
	e.srv, e.unders = nil, nil
	e.mediad(t)
	tok, rows := dmfQuery(t, dmfDrive(t, e.dest, "query", "Download"))
	if rows["Download/real.txt"] != "42 0 0" {
		t.Fatalf("restored row = %q, want eligible \"42 0 0\"", rows["Download/real.txt"])
	}
	if got := dmfDrive(t, e.dest, "apply", "Download", tok); got != "OK 1 0 0\n" {
		t.Errorf("apply with no overlay = %q, want OK 1 0 0", got)
	}
	if e.exists("Download/real.txt") {
		t.Error("the restored file of a profile with no overlay was not deleted")
	}
	if !deleteMediaWorkerWanted([]string{"s3", "n", "p", "u", "c", "/data/media/10", "mc"}, e.dest) {
		t.Error("a mediad serving #media does not want the delete worker")
	}
	if deleteMediaWorkerWanted([]string{"s3", "n", "p", "u", "c"}, e.dest) || deleteMediaWorkerWanted(
		[]string{"s3", "n", "p", "u", "c", "m", "mc"}, "") {
		t.Error("the delete worker is wanted without the #media scope or a state dir")
	}
	src, err := os.ReadFile("mediafs.go")
	if err != nil {
		t.Fatal(err)
	}
	body := string(src)
	for _, w := range []string{
		"if len(allMounts) == 0 && lander == nil && !deleter {",
		"if !mediadServe(ch, len(allMounts) > 0 || deleter, lander.doneC()) {",
	} {
		if !strings.Contains(body, w) {
			t.Errorf("runMediad lacks %q: with no overlay and no background restore, mediad exits and apply has no worker", w)
		}
	}
	i, j := strings.Index(body, "deleter := deleteMediaWorkerWanted("), strings.Index(body, "dlog(\"mediad: nothing mounted -> exiting\")")
	if i < 0 || j < 0 || i > j {
		t.Error("the delete worker decision must come before the nothing-mounted exit")
	}
}

// RF-007: a restored file whose content changed while its size and modification time stayed the saved ones (an app
// wrote same-length bytes and set the time back) is not provably unchanged: the query marks it unsaved, the
// confirmation's set leaves it out, and apply never deletes it.
func TestDeleteMediaFolderChangedContentKept(t *testing.T) {
	e := dmfSetup(t, "dmf-samesize", dmfManifest(), true)
	p := filepath.Join(e.hidden, "real.txt")
	if err := os.WriteFile(p, []byte(strings.Repeat("x", 30)), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(p, dmfMT, dmfMT); err != nil {
		t.Fatal(err)
	}
	e.mediad(t)
	tok, rows := dmfQuery(t, dmfDrive(t, e.dest, "query", "Download"))
	if rows["Download/real.txt"] != "42 0 1" {
		t.Errorf("changed-content row = %q, want unsaved \"42 0 1\"", rows["Download/real.txt"])
	}
	if got := dmfDrive(t, e.dest, "apply", "Download", tok); got != "OK 2 0 0\n" {
		t.Errorf("apply = %q, want OK 2 0 0 (the two stubs only)", got)
	}
	if b, err := os.ReadFile(p); err != nil || string(b) != strings.Repeat("x", 30) {
		t.Errorf("the changed restored file was deleted or altered: %q, %v", b, err)
	}
}

// RF-007: mediad proves the content again under its lease, whatever the request says: a request naming a restored
// file whose content changed after the plan (same size, same time) skips it, a worker with no #media key deletes no
// restored file, and the unchanged file is deleted.
func TestDeleteMediaFolderWorkerProvesContent(t *testing.T) {
	e := dmfSetup(t, "dmf-workerproof", dmfManifest(), true)
	r := e.m.Ess["Download/real.txt"]
	req := func() {
		t.Helper()
		l := deleteMediaReqHead + " " + strings.Repeat("c", 64) + " " + strconv.Itoa(e.m.Version) + " " + e.session + "\n" +
			"l " + hex.EncodeToString([]byte("Download/real.txt")) + " " + strconv.FormatInt(r.Size, 10) + " " +
			strconv.FormatInt(r.MT, 10) + " " + strings.Join(essChunksOf(e.m, r), ",") + "\n"
		if err := os.WriteFile(filepath.Join(e.dest, deleteMediaReqFile), []byte(l), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	result := func() string {
		t.Helper()
		b, _ := os.ReadFile(filepath.Join(e.dest, deleteMediaResFile))
		os.Remove(filepath.Join(e.dest, deleteMediaResFile))
		return strings.TrimPrefix(strings.TrimSpace(string(b)), strings.Repeat("c", 64)+" ")
	}
	p := filepath.Join(e.hidden, "real.txt")
	saved, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	put := func(b []byte) {
		t.Helper()
		if err := os.WriteFile(p, b, 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(p, dmfMT, dmfMT); err != nil {
			t.Fatal(err)
		}
	}
	put([]byte(strings.Repeat("y", 30)))
	req()
	if !e.work() {
		t.Fatal("request not taken")
	}
	if got := result(); got != "0 1 0" {
		t.Errorf("changed content: result %q, want 0 1 0", got)
	}
	if b, _ := os.ReadFile(p); string(b) != strings.Repeat("y", 30) {
		t.Error("mediad deleted or altered a restored file whose content is not the saved content")
	}
	put(saved)
	req()
	if !deleteMediaWork(e.dest, e.media, e.session, e.srv, e.unders, func() []byte { return nil }) {
		t.Fatal("request not taken")
	}
	if got := result(); got != "0 1 0" || !e.exists("Download/real.txt") {
		t.Errorf("no key: result %q, want 0 1 0 and the file kept", got)
	}
	req()
	if !e.work() {
		t.Fatal("request not taken")
	}
	if got := result(); got != "1 0 0" || e.exists("Download/real.txt") {
		t.Errorf("saved content: result %q, want 1 0 0 and the file gone", got)
	}
}

// RF-007: the content proof is the seal's own identity. Files sealed by a real #media push (a small one and one large
// enough for several chunks) prove saved; the same files with one byte changed, the size and time kept, do not, nor
// does a short read or the wrong key.
func TestDeleteMediaFolderProofMatchesTheSeal(t *testing.T) {
	t.Setenv("NOWHERE_ONDEMAND_MEDIA", "")
	t.Setenv("NOWHERE_CARRY_ESSENTIAL_MEDIA", "1")
	t.Setenv("NOWHERE_MEDIA_TOMBSTONES", "")
	t.Setenv("NOWHERE_STATE", t.TempDir())
	a, _ := twoWriters(t, "dmf-proof-seal", "dmf proof seal pass")
	big := make([]byte, 9<<20)
	for i := range big {
		big[i] = byte(i*7 + i/4099)
	}
	files := map[string]string{"Download/small.txt": "a small saved file", "Download/big.bin": string(big)}
	for rel, body := range files {
		a.putAt(rel, body, dmfMT)
	}
	if msg := a.seal("#media"); msg != "" {
		t.Fatalf("setup seal: %s", msg)
	}
	m := headManifestOf(t, a.base, a.name+"#media", a.pass)
	key := resolveDK(a.base, a.name+"#media", a.pass, nil)
	if len(key) == 0 {
		t.Fatal("no #media key")
	}
	multi := false
	for rel := range files {
		r, ok := m.Ess[rel]
		if !ok {
			t.Fatalf("%s is not in the Ess index; the fixture proves nothing", rel)
		}
		want := essChunksOf(m, r)
		multi = multi || len(want) > 1
		p := filepath.Join(a.work, filepath.FromSlash(rel))
		fi, err := os.Lstat(p)
		if err != nil {
			t.Fatal(err)
		}
		if !localContentSaved(p, fi, rel, key, m.Version, want) {
			t.Errorf("%s: the sealed file does not prove saved", rel)
		}
		if localContentSaved(p, fi, rel, []byte("another-key-0123456789abcdef0123"), m.Version, want) {
			t.Errorf("%s: proved saved with another key", rel)
		}
		f, err := os.Open(p)
		if err != nil {
			t.Fatal(err)
		}
		short := io.LimitReader(f, fi.Size()-1)
		if deleteSealsToSaved(short, fi, rel, key, m.Version, want) {
			t.Errorf("%s: a short read proved saved", rel)
		}
		f.Close()
		b := []byte(files[rel])
		b[len(b)/2] ^= 0x01
		if err := os.WriteFile(p, b, 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(p, dmfMT, dmfMT); err != nil {
			t.Fatal(err)
		}
		fi2, _ := os.Lstat(p)
		if fi2.Size() != fi.Size() || !fi2.ModTime().Equal(fi.ModTime()) {
			t.Fatalf("%s: the rewrite moved the size or the time", rel)
		}
		if localContentSaved(p, fi2, rel, key, m.Version, want) {
			t.Errorf("%s: one changed byte, same size and time, still proved saved", rel)
		}
	}
	if !multi {
		t.Error("no file sealed to more than one chunk: the multi-chunk proof is untested")
	}
}

// RF-008: a hand-off interrupted after it published its request leaves the request in the state directory. Another
// profile then signs in. The reap removes the stale request, mediad's start removes it, and a mediad that meets it
// anyway (the request planted again after both) refuses it: the later profile's matching stub and pending file stay,
// and the refusal is unanswered and names no file.
func TestDeleteMediaFolderStaleSessionRequestRefused(t *testing.T) {
	e := dmfSetup(t, "dmf-stale-session-b", dmfManifest(), true)
	l := dmfPendingLander(t, e)
	hx := func(s string) string { return hex.EncodeToString([]byte(s)) }
	old := deleteMediaSessionTag("dmf-stale-session-a", "pass-dmf-stale-session-a", "11")
	if old == e.session {
		t.Fatal("two sessions share one tag")
	}
	stale := deleteMediaReqHead + " " + strings.Repeat("d", 64) + " 2 " + old + "\n" +
		"s " + hx("Download/a.bin") + " 90 0\n" +
		"p " + hx("Download/notlanded.txt") + " 6 " + strconv.FormatInt(dmfMT.UnixNano(), 10) + "\n"
	req := filepath.Join(e.dest, deleteMediaReqFile)
	plant := func() {
		t.Helper()
		for _, n := range deleteMediaStaleFiles {
			if err := os.WriteFile(filepath.Join(e.dest, n), []byte(stale), 0o600); err != nil {
				t.Fatal(err)
			}
		}
	}
	gone := func(when string) {
		t.Helper()
		for _, n := range deleteMediaStaleFiles {
			if _, err := os.Lstat(filepath.Join(e.dest, n)); !errors.Is(err, os.ErrNotExist) {
				t.Errorf("%s: %s is still in the state directory", when, n)
			}
		}
	}
	// The interrupted session ends: its marker goes and the reap runs with no session live.
	plant()
	if err := os.Remove(filepath.Join(e.dest, ".roamsession")); err != nil {
		t.Fatal(err)
	}
	if _, kept := reapSessionLists(e.dest); kept {
		t.Fatal("the reap kept the lists with no session")
	}
	gone("after the reap")
	// The next session's mediad starts.
	plant()
	clearDeleteMediaFiles(e.dest)
	gone("after mediad's start")
	// The request is there anyway when the new session's worker polls.
	if err := os.WriteFile(req, []byte(stale), 0o600); err != nil {
		t.Fatal(err)
	}
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	oldErr := os.Stderr
	os.Stderr = w
	took := e.work()
	os.Stderr = oldErr
	w.Close()
	out, _ := io.ReadAll(r)
	r.Close()
	if !took {
		t.Fatal("the stale request was not taken off the state directory")
	}
	if e.srv.isDeleted("Download/a.bin") {
		t.Error("the later session's stub was deleted by the earlier session's request")
	}
	if l.isDropped("Download/notlanded.txt") || loadLandedRoster(l.ref, l.dk)("Download/notlanded.txt") {
		t.Error("the later session's pending file was deleted by the earlier session's request")
	}
	if _, err := os.Lstat(filepath.Join(e.dest, deleteMediaResFile)); !errors.Is(err, os.ErrNotExist) {
		t.Error("mediad answered another session's request")
	}
	gone("after the refusal")
	if got := strings.TrimSpace(string(out)); got != "mediad: delete-media-folder: refused a request of another session" {
		t.Errorf("refusal log = %q", got)
	}
	// The same request with this session's tag is carried out: the refusal above is the binding, not a bad request.
	if err := os.WriteFile(req, []byte(strings.Replace(stale, old, e.session, 1)), 0o600); err != nil {
		t.Fatal(err)
	}
	if !e.work() {
		t.Fatal("this session's request was not taken")
	}
	if !e.srv.isDeleted("Download/a.bin") || !l.isDropped("Download/notlanded.txt") {
		t.Error("this session's own request did not delete its stub and pending file")
	}
}
