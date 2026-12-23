package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// NWP-20270102-23: an issue report carries the CPU numbering (cpu_n, cpu_capacity, cpu_maxfreq_khz, cpu_read) and the
// dex2oat thread and CPU-set properties (dex2oat_props), at every scope (report_cpu.go).

// cpuTreeFixture points cpuSysDir at a new temp dir and returns it. It does not create the dir's CPUs.
func cpuTreeFixture(t *testing.T) string {
	t.Helper()
	old := cpuSysDir
	t.Cleanup(func() { cpuSysDir = old })
	cpuSysDir = filepath.Join(t.TempDir(), "cpu")
	if err := os.Mkdir(cpuSysDir, 0o755); err != nil {
		t.Fatal(err)
	}
	return cpuSysDir
}

// writeCPU makes cpu<n> with the two values; an empty value means that file is not written.
func writeCPU(t *testing.T, dir string, n int, capacity, maxfreq string) {
	t.Helper()
	d := filepath.Join(dir, fmt.Sprintf("cpu%d", n))
	if err := os.MkdirAll(filepath.Join(d, "cpufreq"), 0o755); err != nil {
		t.Fatal(err)
	}
	if capacity != "" {
		if err := os.WriteFile(filepath.Join(d, "cpu_capacity"), []byte(capacity+"\n"), 0o444); err != nil {
			t.Fatal(err)
		}
	}
	if maxfreq != "" {
		if err := os.WriteFile(filepath.Join(d, "cpufreq", "cpuinfo_max_freq"), []byte(maxfreq+"\n"), 0o444); err != nil {
			t.Fatal(err)
		}
	}
}

// cpuPropsStub answers readBootProp from props; a prop not in the map fails like a refused read.
func cpuPropsStub(t *testing.T, props map[string]string) {
	t.Helper()
	old := readBootProp
	readBootProp = func(p string) (string, error) {
		v, ok := props[p]
		if !ok {
			return "", errors.New("exit status 1")
		}
		return v, nil
	}
	t.Cleanup(func() { readBootProp = old })
}

// tenCoreTree writes ten CPUs in three capacity classes: cpu0-7, cpu9 and cpu10 (no cpu8, so cpu10 sorts after cpu9
// by number and before cpu2 by text). Also a few names that are not CPUs.
func tenCoreTree(t *testing.T) (wantCap, wantFreq string) {
	t.Helper()
	dir := cpuTreeFixture(t)
	var caps, freqs []string
	for _, n := range []int{0, 1, 2, 3, 4, 5, 6, 7, 9, 10} {
		c := "160"
		switch {
		case n >= 9:
			c = "1024"
		case n >= 4:
			c = "512"
		}
		f := fmt.Sprintf("%d", 1800000+n*1000)
		writeCPU(t, dir, n, c, f)
		caps, freqs = append(caps, c), append(freqs, f)
	}
	for _, name := range []string{"cpufreq", "cpuidle", "cpu_x", "cpu1a"} {
		if err := os.Mkdir(filepath.Join(dir, name), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	for _, name := range []string{"possible", "online"} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte("0-10\n"), 0o444); err != nil {
			t.Fatal(err)
		}
	}
	return strings.Join(caps, ","), strings.Join(freqs, ",")
}

func wantCPUKey(t *testing.T, label string, m map[string]string, k, want string) {
	t.Helper()
	if got, ok := m[k]; !ok || got != want {
		t.Errorf("%s: %s = %q (present %v), want %q", label, k, got, ok, want)
	}
}

// C1: ten CPUs, three capacity classes, both lists in numeric order.
func TestCpuTopologyNumericOrder(t *testing.T) {
	cpuPropsStub(t, nil)
	wantCap, wantFreq := tenCoreTree(t)
	m := cpuTopologyMarker()
	wantCPUKey(t, "C1", m, "cpu_n", "10")
	wantCPUKey(t, "C1", m, "cpu_capacity", wantCap)
	wantCPUKey(t, "C1", m, "cpu_maxfreq_khz", wantFreq)
	wantCPUKey(t, "C1", m, "cpu_read", "ok")
	if !strings.HasSuffix(m["cpu_maxfreq_khz"], "1809000,1810000") {
		t.Errorf("C1: cpu10 is not after cpu9: cpu_maxfreq_khz = %q", m["cpu_maxfreq_khz"])
	}
}

// C2: a missing cpu_capacity gives "?" in its place and cpu_read=partial.
func TestCpuTopologyMissingValueIsUnknown(t *testing.T) {
	cpuPropsStub(t, nil)
	dir := cpuTreeFixture(t)
	writeCPU(t, dir, 0, "160", "1800000")
	writeCPU(t, dir, 1, "", "1800000")
	writeCPU(t, dir, 2, "1024", "")
	m := cpuTopologyMarker()
	wantCPUKey(t, "C2", m, "cpu_n", "3")
	wantCPUKey(t, "C2", m, "cpu_capacity", "160,?,1024")
	wantCPUKey(t, "C2", m, "cpu_maxfreq_khz", "1800000,1800000,?")
	wantCPUKey(t, "C2", m, "cpu_read", "partial")
}

// C3: a value with anything but digits gives "?", and the raw value is not in the marker.
func TestCpuTopologyNonDigitIsUnknown(t *testing.T) {
	cpuPropsStub(t, nil)
	dir := cpuTreeFixture(t)
	writeCPU(t, dir, 0, "160", "1800000")
	writeCPU(t, dir, 1, "big/core", "-5")
	m := cpuTopologyMarker()
	wantCPUKey(t, "C3", m, "cpu_capacity", "160,?")
	wantCPUKey(t, "C3", m, "cpu_maxfreq_khz", "1800000,?")
	wantCPUKey(t, "C3", m, "cpu_read", "partial")
	for k, v := range m {
		if strings.Contains(v, "core") || strings.Contains(v, "-5") {
			t.Errorf("C3: %s carries a raw value: %q", k, v)
		}
	}
}

// C4: an absent dir gives cpu_read=absent and no list keys; dex2oat_props is still there.
func TestCpuTopologyAbsentDir(t *testing.T) {
	cpuPropsStub(t, nil)
	old := cpuSysDir
	t.Cleanup(func() { cpuSysDir = old })
	cpuSysDir = filepath.Join(t.TempDir(), "no-such-dir")
	m := cpuTopologyMarker()
	wantCPUKey(t, "C4", m, "cpu_read", "absent")
	for _, k := range []string{"cpu_n", "cpu_capacity", "cpu_maxfreq_khz"} {
		if v, ok := m[k]; ok {
			t.Errorf("C4: %s = %q is set for an absent dir", k, v)
		}
	}
	if _, ok := m["dex2oat_props"]; !ok {
		t.Error("C4: dex2oat_props is not set for an absent dir")
	}
}

// More than cpuListCap CPUs: all are counted, cpuListCap are listed, and cpu_read=partial. An empty dir reads ok.
func TestCpuTopologyCapAndEmpty(t *testing.T) {
	cpuPropsStub(t, nil)
	dir := cpuTreeFixture(t)
	for n := 0; n <= cpuListCap; n++ {
		writeCPU(t, dir, n, "100", "1000")
	}
	m := cpuTopologyMarker()
	wantCPUKey(t, "cap", m, "cpu_n", fmt.Sprint(cpuListCap+1))
	wantCPUKey(t, "cap", m, "cpu_capacity", strings.TrimSuffix(strings.Repeat("100,", cpuListCap), ","))
	wantCPUKey(t, "cap", m, "cpu_read", "partial")

	cpuTreeFixture(t)
	m = cpuTopologyMarker()
	wantCPUKey(t, "empty", m, "cpu_n", "0")
	wantCPUKey(t, "empty", m, "cpu_capacity", "")
	wantCPUKey(t, "empty", m, "cpu_read", "ok")
}

// C5: dex2oat_props renders the stub's values in order: a value as read, "-" for empty, "?" for a failed read or a
// value with anything but digits and commas (or longer than 64).
func TestCpuTopologyDex2oatProps(t *testing.T) {
	cpuTreeFixture(t)
	long := strings.Repeat("1", 64)
	cpuPropsStub(t, map[string]string{
		"dalvik.vm.dex2oat-threads":            "2\n",
		"dalvik.vm.dex2oat-cpu-set":            "0,1,2,3\n",
		"dalvik.vm.boot-dex2oat-threads":       "\n",
		"dalvik.vm.boot-dex2oat-cpu-set":       "0-3\n",
		"dalvik.vm.background-dex2oat-threads": long,
		"dalvik.vm.background-dex2oat-cpu-set": long + "1",
		"dalvik.vm.restore-dex2oat-threads":    "4;x=1",
		// dalvik.vm.restore-dex2oat-cpu-set: not in the map, so the read fails.
	})
	want := "dalvik.vm.dex2oat-threads=2;dalvik.vm.dex2oat-cpu-set=0,1,2,3;dalvik.vm.boot-dex2oat-threads=-;" +
		"dalvik.vm.boot-dex2oat-cpu-set=?;dalvik.vm.background-dex2oat-threads=" + long + ";" +
		"dalvik.vm.background-dex2oat-cpu-set=?;dalvik.vm.restore-dex2oat-threads=?;dalvik.vm.restore-dex2oat-cpu-set=?"
	wantCPUKey(t, "C5", cpuTopologyMarker(), "dex2oat_props", want)
}

// C6: a built report carries every key, at the gate and in a session.
func TestCpuTopologyInReport(t *testing.T) {
	bootPropFixture(t, map[string]string{"dalvik.vm.dex2oat-threads": "2\n"})
	wantCap, wantFreq := tenCoreTree(t)
	for _, deviceScope := range []bool{true, false} {
		name := ""
		if !deviceScope {
			name = "cputopo2453a"
		}
		st := buildIssueReport(name, deviceScope, "", nil, nil).Status
		label := fmt.Sprintf("C6 deviceScope=%v", deviceScope)
		wantCPUKey(t, label, st, "cpu_n", "10")
		wantCPUKey(t, label, st, "cpu_capacity", wantCap)
		wantCPUKey(t, label, st, "cpu_maxfreq_khz", wantFreq)
		wantCPUKey(t, label, st, "cpu_read", "ok")
		if !strings.HasPrefix(st["dex2oat_props"], "dalvik.vm.dex2oat-threads=2;dalvik.vm.dex2oat-cpu-set=?;") {
			t.Errorf("%s: dex2oat_props = %q", label, st["dex2oat_props"])
		}
	}
}
