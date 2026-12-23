"""Runs a build without access to running apps and their database: confine.py PORT[-PORT],... COMMAND [ARGUMENT...]

The command and everything it starts cannot open TCP connections to these ports (Landlock, Linux 6.7 or newer). If the
kernel cannot enforce this, the command does not run.
"""
import ctypes
import os
import sys

CREATE_RULESET, ADD_RULE, RESTRICT_SELF = 444, 445, 446
NET_PORT, CONNECT_TCP = 2, 2
NO_NEW_PRIVS = 38

libc = ctypes.CDLL(None, use_errno=True)


def call(function, *args):
    result = function(*args)
    if result < 0:
        sys.exit(f"Cannot separate the build from running apps: {os.strerror(ctypes.get_errno())}")
    return result


blocked = set()
for part in sys.argv[1].split(","):
    first, _, last = part.partition("-")
    blocked.update(range(int(first), int(last or first) + 1))

handled = (ctypes.c_uint64 * 2)(0, CONNECT_TCP)  # files, network
ruleset = call(libc.syscall, CREATE_RULESET, handled, ctypes.sizeof(handled), 0)
rule = (ctypes.c_uint64 * 2)(CONNECT_TCP, 0)  # what is allowed, port
for port in range(65536):
    if port not in blocked:
        rule[1] = port
        call(libc.syscall, ADD_RULE, ruleset, NET_PORT, rule, 0)
call(libc.prctl, NO_NEW_PRIVS, 1, 0, 0, 0)
call(libc.syscall, RESTRICT_SELF, ruleset, 0)
os.execvp(sys.argv[2], sys.argv[2:])
