package main

import (
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

// cpuSysDir is the kernel's CPU directory. A var so tests point it at a temp tree.
var cpuSysDir = "/sys/devices/system/cpu"

// cpuListCap bounds how many CPUs cpu_capacity and cpu_maxfreq_khz list. cpu_n still counts every CPU directory.
const cpuListCap = 64

var (
	// reCPUDirName is a CPU directory's name: "cpu" and decimal digits only (not cpufreq, cpuidle, cpu_capacity).
	reCPUDirName = regexp.MustCompile(`^cpu([0-9]{1,9})$`)
	// reCPUValue is the shape of one sysfs value the marker keeps: decimal digits only.
	reCPUValue = regexp.MustCompile(`^[0-9]{1,12}$`)
	// reDex2oatProp is the shape of one dex2oat property value the marker keeps: a thread count or a CPU list.
	reDex2oatProp = regexp.MustCompile(`^[0-9,]{1,64}$`)
)

// dex2oatProps are the properties dex2oat_props lists, in this order. Each one is under dalvik.vm.
var dex2oatProps = []string{
	"dalvik.vm.dex2oat-threads", "dalvik.vm.dex2oat-cpu-set",
	"dalvik.vm.boot-dex2oat-threads", "dalvik.vm.boot-dex2oat-cpu-set",
	"dalvik.vm.background-dex2oat-threads", "dalvik.vm.background-dex2oat-cpu-set",
	"dalvik.vm.restore-dex2oat-threads", "dalvik.vm.restore-dex2oat-cpu-set",
}

// cpuTopologyMarker returns the phone's CPU numbering and its dex2oat thread and CPU-set properties
// (NWP-20270102-23), for the backlog row "The Auto sweep and the after-gate restore run at full priority and make the
// phone hot and slow". The lynx measure of 2026-12-09 put the CPU in dex2oat64, and NWP-20261228-17 capped
// install-time dex2oat at two threads. The row's next decision is the per-device little-core
// dalvik.vm.dex2oat-cpu-set, and endospore.mk says that we had no citable source for each SoC's CPU numbering. An
// issue report is the one diagnostic that every phone already sends, so the report carries the numbering. Nothing on
// the phone reads these keys. They change no priority, thread count or CPU set.
//
//	cpu_n            the count of cpu<N> directories under cpuSysDir
//	cpu_capacity     each cpu<N>/cpu_capacity, in numeric N order, comma-separated; "?" for a missing or bad value
//	cpu_maxfreq_khz  each cpu<N>/cpufreq/cpuinfo_max_freq, in the same order and form
//	cpu_read         ok; partial when a value is "?" or more than cpuListCap CPUs exist (only the first cpuListCap
//	                 are listed); denied, absent or error (bootErrClass) when cpuSysDir cannot be listed, and then
//	                 the three keys above are not set
//	dex2oat_props    <name>=<value> for each of dex2oatProps, joined with ";". <value> is the property when it
//	                 matches reDex2oatProp, "-" when getprop answered empty, "?" when the read failed or the value
//	                 has another shape. A value is never copied raw.
//
// dex2oat_props has a control: every Endospore image sets dalvik.vm.dex2oat-threads=2 (endospore.mk). So "-" there
// means that getprop answered empty in the daemon's domain (the bootReasonMarker case), not that the property is
// unset, and the other "-" values of that report say nothing. The eight reads go through readBootProp one at a time,
// so a report waits at most 8 x bootPropTimeout for them. Every value is a device fact (digits, commas and fixed
// words): no profile, app or path.
func cpuTopologyMarker() map[string]string {
	out := map[string]string{"dex2oat_props": dex2oatPropsValue()}
	ents, err := os.ReadDir(cpuSysDir)
	if err != nil {
		out["cpu_read"] = bootErrClass(err)
		return out
	}
	var nums []string
	for _, e := range ents {
		if m := reCPUDirName.FindStringSubmatch(e.Name()); m != nil && (e.IsDir() || e.Type()&os.ModeSymlink != 0) {
			nums = append(nums, m[1])
		}
	}
	sort.Slice(nums, func(i, j int) bool { return cpuIndexLess(nums[i], nums[j]) })
	read := "ok"
	listed := nums
	if len(listed) > cpuListCap {
		listed, read = listed[:cpuListCap], "partial"
	}
	caps := make([]string, 0, len(listed))
	freqs := make([]string, 0, len(listed))
	for _, n := range listed {
		dir := filepath.Join(cpuSysDir, "cpu"+n)
		c := readCPUValue(filepath.Join(dir, "cpu_capacity"))
		f := readCPUValue(filepath.Join(dir, "cpufreq", "cpuinfo_max_freq"))
		if c == "?" || f == "?" {
			read = "partial"
		}
		caps, freqs = append(caps, c), append(freqs, f)
	}
	out["cpu_n"] = strconv.Itoa(len(nums))
	out["cpu_capacity"] = strings.Join(caps, ",")
	out["cpu_maxfreq_khz"] = strings.Join(freqs, ",")
	out["cpu_read"] = read
	return out
}

// cpuIndexLess orders two decimal digit strings by their number, without parsing them: the shorter one, once leading
// zeros are gone, is the smaller.
func cpuIndexLess(a, b string) bool {
	a, b = strings.TrimLeft(a, "0"), strings.TrimLeft(b, "0")
	if len(a) != len(b) {
		return len(a) < len(b)
	}
	return a < b
}

// readCPUValue reads one sysfs value: its digits, or "?" when the file cannot be read or holds anything else.
func readCPUValue(path string) string {
	b, err := os.ReadFile(path)
	if err != nil {
		return "?"
	}
	v := strings.TrimSpace(string(b))
	if !reCPUValue.MatchString(v) {
		return "?"
	}
	return v
}

// dex2oatPropsValue renders dex2oat_props (see cpuTopologyMarker).
func dex2oatPropsValue() string {
	toks := make([]string, 0, len(dex2oatProps))
	for _, p := range dex2oatProps {
		v, err := readBootProp(p)
		v = strings.TrimSpace(v)
		switch {
		case err != nil:
			v = "?"
		case v == "":
			v = "-"
		case !reDex2oatProp.MatchString(v):
			v = "?"
		}
		toks = append(toks, p+"="+v)
	}
	return strings.Join(toks, ";")
}
