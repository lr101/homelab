#!/usr/bin/env python3
"""Create a consistent SQLite snapshot using the SQLite Online Backup API."""

from __future__ import annotations

import os
import sqlite3
import sys
import tempfile
from pathlib import Path


def main() -> int:
    if len(sys.argv) != 3:
        print(f"Usage: {sys.argv[0]} <source_db> <snapshot_path>", file=sys.stderr)
        return 1

    src = Path(sys.argv[1])
    dst = Path(sys.argv[2])

    if not src.is_file():
        # Remove any stale snapshot so Autorestic never backs up an outdated DB silently
        try:
            dst.unlink(missing_ok=True)
        except OSError as exc:
            print(f"ERROR: failed to remove stale snapshot {dst}: {exc}", file=sys.stderr)
        print(f"ERROR: SQLite source database not found: {src}", file=sys.stderr)
        return 1

    dst.parent.mkdir(parents=True, exist_ok=True)
    os.umask(0o077)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{dst.name}.tmp.", dir=str(dst.parent))
    os.close(fd)
    tmp_path = Path(tmp_name)

    try:
        os.chmod(tmp_path, 0o600)
        with sqlite3.connect(str(src), timeout=30.0) as src_conn:
            with sqlite3.connect(str(tmp_path), timeout=30.0) as dst_conn:
                src_conn.backup(dst_conn)
                dst_conn.commit()
        os.chmod(tmp_path, 0o600)
        os.replace(tmp_path, dst)
        print(f"Created consistent SQLite snapshot: {dst}")
        return 0
    except Exception as exc:
        print(f"ERROR creating SQLite snapshot {src} -> {dst}: {exc}", file=sys.stderr)
        try:
            tmp_path.unlink(missing_ok=True)
        except OSError:
            pass
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
