# Codex log-DB lookup (get_codex_session, Method 2).
# Invoked as: python3 codex_log_thread.py <codex_home> <process_start_epoch> <pid> [<pid> ...]
#
# Codex (>= ~0.140) records its own log in $CODEX_HOME/logs_*.sqlite, table
# `logs`, with process_uuid = 'pid:<pid>:<uuid>' and the thread the line belongs
# to in thread_id. The thread of the newest line a process wrote is the
# conversation it is in right now, including after an in-TUI /resume, which
# neither session-tags.jsonl (gone in current releases) nor the `resume <id>`
# argv follows. Several PIDs may be given (a launcher and its native child);
# the newest line across them wins. Lines older than the process are dropped so
# a recycled PID never matches its predecessor's log. The thread must exist in
# the state DB's `threads` table when that DB is readable. Prints nothing when
# nothing matches, e.g. once Codex has trimmed an idle process's rows.
import glob
import os
import sqlite3
import sys
from pathlib import Path

codex_home = sys.argv[1]
start_raw = sys.argv[2].strip()
pids = [p for p in sys.argv[3:] if p.isdigit()]
if not pids:
    sys.exit(0)
try:
    start = float(start_raw) if start_raw else None
except ValueError:
    start = None
SLACK = 5


def newest(pattern):
    found = sorted(glob.glob(os.path.join(codex_home, pattern)), key=os.path.getmtime, reverse=True)
    return found[0] if found else None


def connect_ro(path):
    return sqlite3.connect(Path(os.path.abspath(path)).as_uri() + "?mode=ro", uri=True, timeout=2)


logs_db = newest("logs_*.sqlite")
if not logs_db:
    sys.exit(0)

known = None
state_db = newest("state_*.sqlite")
if state_db:
    try:
        con = connect_ro(state_db)
        known = {row[0] for row in con.execute("SELECT id FROM threads")}
        con.close()
    except sqlite3.Error:
        known = None

try:
    con = connect_ro(logs_db)
    clauses = " OR ".join("process_uuid LIKE ?" for _ in pids)
    params = ["pid:%s:%%" % p for p in pids]
    sql = "SELECT thread_id, ts FROM logs WHERE thread_id IS NOT NULL AND (" + clauses + ")"
    if start is not None:
        sql += " AND ts >= ?"
        params.append(int(start - SLACK))
    sql += " ORDER BY ts DESC, ts_nanos DESC, id DESC LIMIT 200"
    rows = con.execute(sql, params).fetchall()
    con.close()
except sqlite3.Error:
    sys.exit(0)

for thread_id, _ts in rows:
    if not thread_id:
        continue
    if known is not None and thread_id not in known:
        continue
    print(thread_id)
    break
