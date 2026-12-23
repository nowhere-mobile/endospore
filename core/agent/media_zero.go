package main

// media_zero.go: the #media restore's census of the empty files a head holds (NWP-20270102-05).
//
// The backlog row "Saving a new file into a media folder that still has files waiting in the store can leave an
// empty file" asks, in its part (3), that the empty files already sealed in the store be listed and reported, not
// deleted. Each #media restore counts them from the decoded manifest's per-file index (m.Ess): by type class and
// by folder, in roam.log and in $STATE/mediazero.<uid>, which the session's issue report carries as `media_zero`.
//
// Privacy: only counts leave this file. No name, folder, extension, app or profile is ever printed or written: the
// log lines carry the constant scope "#media", never logProfile, and noteMediaZero takes no profile at all. The
// folder set lives inside mediaZeroCensus and dies with it. Nothing is deleted or rewritten, in the store or on
// the phone.

import (
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"strings"
)

// mediaZero is the census of one #media head: counts only.
type mediaZero struct {
	NoIdx bool // the head carries no per-file index
	Files int  // regular files in the index, `.nomedia` left out
	Zero  int  // of them, the ones of size 0
	Img   int
	Vid   int
	Aud   int
	Oth   int
	Dirs  int // distinct parent folders that hold an empty file
}

// mediaZeroClass maps a lower-cased extension (no dot) to its class; anything else is "oth".
var mediaZeroClass = map[string]string{
	"jpg": "img", "jpeg": "img", "png": "img", "heic": "img", "heif": "img", "webp": "img", "gif": "img", "dng": "img",
	"mp4": "vid", "3gp": "vid", "mkv": "vid", "webm": "vid", "mov": "vid",
	"m4a": "aud", "mp3": "aud", "ogg": "aud", "opus": "aud", "aac": "aud", "wav": "aud", "amr": "aud", "flac": "aud",
}

// mediaZeroCensus counts the empty regular files in m's per-file index. Mode holds Go os.FileMode bits (the seal
// stores uint32(info.Mode())). A `.nomedia` file is empty by design and is not counted at all.
func mediaZeroCensus(m chunkManifest) mediaZero {
	var z mediaZero
	if len(m.Ess) == 0 && !m.EssIdx {
		z.NoIdx = true
		return z
	}
	dirs := map[string]bool{}
	for rel, r := range m.Ess {
		if !os.FileMode(r.Mode).IsRegular() || path.Base(rel) == ".nomedia" {
			continue
		}
		z.Files++
		if r.Size != 0 {
			continue
		}
		z.Zero++
		dirs[path.Dir(rel)] = true
		switch mediaZeroClass[strings.ToLower(strings.TrimPrefix(path.Ext(rel), "."))] {
		case "img":
			z.Img++
		case "vid":
			z.Vid++
		case "aud":
			z.Aud++
		default:
			z.Oth++
		}
	}
	z.Dirs = len(dirs)
	return z
}

// line is the state file's one line, without its newline.
func (z mediaZero) line() string {
	if z.NoIdx {
		return "v=1 noidx"
	}
	return fmt.Sprintf("v=1 files=%d zero=%d img=%d vid=%d aud=%d oth=%d dirs=%d", z.Files, z.Zero, z.Img, z.Vid, z.Aud, z.Oth, z.Dirs)
}

// logLine is the roam.log line. Its scope is the constant "#media": the line never names the profile, not even
// in logProfile's quotes, because roamd appends it to roam.log before any scrub runs.
func (z mediaZero) logLine() string {
	if z.NoIdx {
		return "restore: #media census: no per-file index (NWP-20270102-05)"
	}
	return fmt.Sprintf("restore: #media census: %d of %d file(s) empty (img %d, vid %d, aud %d, oth %d) in %d folder(s); listed, never deleted (NWP-20270102-05)",
		z.Zero, z.Files, z.Img, z.Vid, z.Aud, z.Oth, z.Dirs)
}

// noteMediaZero runs the census of a decoded #media head, prints it, and writes the state line to
// NOWHERE_MEDIAZERO_OUT when set (roamd sets $STATE/mediazero.<uid>). It never fails the restore. It takes no
// profile: every line it prints is fixed text and counts.
func noteMediaZero(m chunkManifest) {
	defer func() {
		if recover() != nil {
			fmt.Println("restore: #media census did not run (NWP-20270102-05)")
		}
	}()
	z := mediaZeroCensus(m)
	fmt.Println(z.logLine())
	if out := os.Getenv("NOWHERE_MEDIAZERO_OUT"); out != "" {
		if err := writeMediaZero(out, z.line()+"\n"); err != nil {
			fmt.Println("restore: #media census was not written (NWP-20270102-05)")
		}
	}
}

// writeMediaZero replaces out with body by a 0600 temp file in the same folder and a rename. The temp file is
// removed on every failure.
func writeMediaZero(out, body string) error {
	f, err := os.CreateTemp(filepath.Dir(out), ".mediazero.*")
	if err != nil {
		return err
	}
	tmp := f.Name()
	ok := false
	defer func() {
		if !ok {
			os.Remove(tmp)
		}
	}()
	if err := f.Chmod(0o600); err != nil {
		f.Close()
		return err
	}
	if _, err := f.WriteString(body); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	if err := os.Rename(tmp, out); err != nil {
		return err
	}
	ok = true
	return nil
}

var mediaZeroLineRE = regexp.MustCompile(`^v=1 (?:noidx|files=[0-9]+ zero=[0-9]+ img=[0-9]+ vid=[0-9]+ aud=[0-9]+ oth=[0-9]+ dirs=[0-9]+)$`)

const mediaZeroMaxBytes = 256

// mergeMediaZero sets the report's `media_zero` from <dest>/mediazero.<uid>: session scope only, this session's uid
// only. A caller-sent value is always dropped. An absent file adds nothing; a file that fails the grammar, or is
// over mediaZeroMaxBytes, adds `unreadable`.
func mergeMediaZero(status map[string]string, dest, uid string, deviceScope bool) {
	delete(status, "media_zero") // a nil map is safe
	if deviceScope || status == nil || uid == "" || strings.Trim(uid, "0123456789") != "" {
		return
	}
	f, err := os.Open(filepath.Join(dest, "mediazero."+uid))
	if err != nil {
		if !os.IsNotExist(err) {
			status["media_zero"] = "unreadable"
		}
		return
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, mediaZeroMaxBytes+1))
	if err != nil || len(b) > mediaZeroMaxBytes {
		status["media_zero"] = "unreadable"
		return
	}
	line := strings.TrimSuffix(string(b), "\n")
	if !mediaZeroLineRE.MatchString(line) {
		status["media_zero"] = "unreadable"
		return
	}
	status["media_zero"] = line
}
