#!/usr/bin/env python3
"""采样西窗 Docket App 的资源基线（macOS libproc，无需 ps/top）。

用法：python3 scripts/measure-idle.py <pid> [采样秒数，默认 10]
输出：区间内 CPU 时间增量、RSS / footprint / wired、空闲唤醒次数、pageins。
对应 docs/调度与发布方案.md §1 / §7。
"""
import ctypes
import struct
import sys
import time

lib = ctypes.CDLL("/usr/lib/libproc.dylib")
lib.proc_pid_rusage.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_void_p]
lib.proc_pid_rusage.restype = ctypes.c_int


def sample(pid: int) -> dict:
    buf = ctypes.create_string_buffer(512)
    r = lib.proc_pid_rusage(pid, 2, buf)  # RUSAGE_INFO_V2
    if r != 0:
        raise RuntimeError(f"proc_pid_rusage failed r={r}")
    raw = buf.raw
    vals = struct.unpack("<10Q", raw[16:96])
    # ri_user_time, ri_system_time, ri_pkg_idle_wkups, ri_interrupt_wkups, ri_pageins,
    # ri_wired_size, ri_resident_size, ri_phys_footprint, ri_proc_start_abstime, ri_proc_exit_abstime
    return {
        "user": vals[0], "sys": vals[1], "pkg_wk": vals[2], "int_wk": vals[3],
        "pageins": vals[4], "wired": vals[5], "rss": vals[6], "foot": vals[7],
    }


def main() -> None:
    pid = int(sys.argv[1])
    secs = float(sys.argv[2]) if len(sys.argv) > 2 else 10.0
    a = sample(pid)
    t0 = time.monotonic()
    time.sleep(secs)
    b = sample(pid)
    dt = time.monotonic() - t0
    print(f"interval={dt:.2f}s")
    print(f"cpu_time_delta_ns={b['user'] - a['user'] + b['sys'] - a['sys']} "
          f"(user {b['user'] - a['user']} sys {b['sys'] - a['sys']})")
    print(f"rss={b['rss'] / 1048576:.1f}MB foot={b['foot'] / 1048576:.1f}MB "
          f"wired={b['wired'] / 1048576:.1f}MB")
    print(f"wakeups_delta: pkg_idle={b['pkg_wk'] - a['pkg_wk']} "
          f"interrupt={b['int_wk'] - a['int_wk']}")
    print(f"pageins_delta={b['pageins'] - a['pageins']}")


if __name__ == "__main__":
    main()
