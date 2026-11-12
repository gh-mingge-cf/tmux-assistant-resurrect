# CodeBuddy log lookup (get_codebuddy_session, Method 1).
# Invoked as: python3 codebuddy_log_session.py <codebuddy_home> <pid> <process_start_epoch>
#
# CodeBuddy logs every change of the TUI's main conversation -- startup, /clear
# and an in-TUI /resume alike -- as
#
#   [MM/DD/YYYY, h:mm:ss AM.mmm] [Info] [pid=<pid>] [waitFor] Registered mainSession: id=<id>, meta=...
#
# under <codebuddy_home>/logs/<YYYY-MM-DD>/<cwd-name>__<hash>.log. SessionStart
# does not fire for /resume, so this is the only source that follows it. The
# newest such line for the PID that is not older than the process wins; lines
# from an earlier process that held the same PID are dropped by that bound.
# Prints nothing when no line matches.
import glob
import os
import re
import sys
from datetime import datetime, timedelta

home, pid_raw, start_raw = sys.argv[1], sys.argv[2], sys.argv[3].strip()
if not pid_raw.isdigit():
    sys.exit(0)
try:
    start = float(start_raw) if start_raw else None
except ValueError:
    start = None

needle = "[pid=%s] [waitFor] Registered mainSession: id=" % pid_raw
line_re = re.compile(
    r"^\[(\d{1,2}/\d{1,2}/\d{4}, \d{1,2}:\d{2}:\d{2} [AP]M)\.\d+\].*"
    + re.escape(needle)
    + r"([0-9A-Za-z][0-9A-Za-z_-]*)"
)
# Clock skew between `ps` and the logger, and a whole-second log timestamp.
SLACK = 5

# Only day directories that can hold lines from this process.
first_day = None
if start is not None:
    first_day = (datetime.fromtimestamp(start) - timedelta(days=1)).strftime("%Y-%m-%d")

best_ts, best_id = None, ""
for day_dir in glob.glob(os.path.join(home, "logs", "????-??-??")):
    if first_day is not None and os.path.basename(day_dir) < first_day:
        continue
    for path in glob.glob(os.path.join(day_dir, "*.log")):
        try:
            if start is not None and os.path.getmtime(path) < start - SLACK:
                continue
            with open(path, "r", encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    if needle not in line:
                        continue
                    m = line_re.match(line)
                    if not m:
                        continue
                    try:
                        ts = datetime.strptime(m.group(1), "%m/%d/%Y, %I:%M:%S %p").timestamp()
                    except ValueError:
                        continue
                    if start is not None and ts < start - SLACK:
                        continue
                    sid = m.group(2)
                    # Placeholders that --resume cannot use.
                    if re.match(r"^(interactive|prewarm|daemon|manual)-", sid):
                        continue
                    if best_ts is None or ts >= best_ts:
                        best_ts, best_id = ts, sid
        except OSError:
            continue

if best_id:
    print(best_id)
