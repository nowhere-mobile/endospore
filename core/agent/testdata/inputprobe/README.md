# inputprobe fixtures (NWP-20261216-01)

SYNTHETIC. No device capture of `dumpsys input` exists in this repository. Each file is written by hand from
the AOSP InputDispatcher dump format: `InputDispatcher::dump`, `InputDispatcher::dumpDispatchStateLocked`,
`FocusResolver::dump` / `dumpFocusedWindows`, `InputDispatcher::dumpQueue` and
`InputDispatcher::updateLastAnrStateLocked` (frameworks/native/services/inputflinger/dispatcher, the LineageOS lineage-21.0 copy: a connection line carries `channelName` and no `windowName`, and an optional `InputState:` line follows its queues).
The window names, packages and events are invented. `TestInputProbeAndroid17Format` rewrites these files to the form
Android 17 prints (`isFocusMonitor=`, no line for an empty queue).

| File | Expected line |
| --- | --- |
| held-waitq.txt | `inputprobe focus=1 conn=1 waitq=3 outq=1 oldest=12480 anr=0` |
| unresponsive.txt | `inputprobe focus=1 conn=2 waitq=1 outq=2 oldest=8211 anr=1` |
| healthy.txt | `inputprobe focus=1 conn=1 waitq=0 outq=0 oldest=-1 anr=0` |
| other-focus.txt | `inputprobe focus=2 conn=1 waitq=0 outq=0 oldest=-1 anr=0` |
| no-gate.txt | `inputprobe focus=0 conn=0 waitq=0 outq=0 oldest=-1 anr=0` |
| caps.txt | `inputprobe focus=1 conn=2 waitq=99 outq=99 oldest=600000 anr=0` |
| unparseable.txt | `inputprobe unread` |
| truncated.txt | `inputprobe unread` |
| two-gates.txt | `inputprobe unread` |
