#!/usr/bin/env python
"""Why does a query that worked a minute ago get cancelled?

    python diagnose_pooler.py            # both poolers
    python diagnose_pooler.py --port 5432

On 2026-10-05 `check_db_endpoints.py` connected on BOTH 6543 and 5432 and
ran `SELECT version(), current_user, ...` on each. Minutes later, through
5432:

    apply_migration.py 021_cost_claims.sql
        -> QueryCanceled: canceling statement due to USER REQUEST
    pytest tests/test_cost_claims.py
        -> QueryCanceled: canceling statement due to STATEMENT TIMEOUT
           on SELECT count(*) FROM information_schema.tables
           23 errors in 280s, so ~12s per attempt

Those two messages are NOT the same event and the difference is the whole
reason this file exists:

    "due to statement timeout"  the server's own statement_timeout fired.
                                The query was too slow for the budget.
    "due to user request"       something sent a CancelRequest on that
                                backend. psycopg2 does not do this by
                                itself and there was no Ctrl-C, which
                                leaves the POOLER as the sender.

So there are three candidate explanations and they want different fixes:

  A  the query really is slow.  `information_schema.tables` is a view
     over pg_class that evaluates privilege functions per relation; it is
     famously slow and it is the WRONG TOOL for "does this table exist".
     If this is the cause the bug is in my test, not the database.
  B  the statement is BLOCKED on a lock, and the timeout is just what
     eventually notices.  021 takes a ShareRowExclusiveLock on
     `organizations` for the FK and AccessExclusiveLock on two views.
  C  the pooler is killing it — saturation, or a session-mode query
     ceiling independent of statement_timeout.

Every probe below is timed and carries its own lock_timeout, so a
blocked probe REPORTS that it is blocked instead of hanging and leaving
us to guess again. Duration is the measurement; the error text is the
label.

NEVER PRINTS THE PASSWORD. Error text from the driver can echo the DSN,
so it is redacted before it reaches stdout, the same control as in
check_db_endpoints.py.

WHY TIMEOUTS ARE SENT IN THE SAME EXECUTE AS THE QUERY
======================================================
6543 is the transaction pooler: a different backend per statement, so a
standalone `SET statement_timeout` is forgotten before the next line
runs.  Sending `SET ...; SELECT ...` as one execute is the only form
that holds on both endpoints.  That also means these probes take no
parameters — the table name is a hardcoded literal, not user input.
"""

from __future__ import annotations

import argparse
import sys
import time
from urllib.parse import urlparse, urlunparse

try:
    from dotenv import load_dotenv
    load_dotenv()
except ImportError:
    pass

import os

try:
    import psycopg2
except ImportError:
    sys.exit("psycopg2 is not installed in this environment")


GUARD = "SET statement_timeout='60s'; SET lock_timeout='5s'; "

SETTINGS = """
SELECT current_user,
       current_setting('statement_timeout'),
       current_setting('lock_timeout'),
       current_setting('idle_in_transaction_session_timeout'),
       pg_backend_pid(),
       current_setting('server_version')
"""

# What the test fixture actually runs. The suspect.
INFO_SCHEMA = """
SELECT count(*) FROM information_schema.tables
 WHERE table_schema='public' AND table_name = 'cost_claims'
"""

# What it should run instead: one index lookup, no privilege functions.
CATALOG = "SELECT to_regclass('public.cost_claims') IS NOT NULL"

RELCOUNT = "SELECT count(*) FROM pg_class"

ACTIVITY = """
SELECT state,
       count(*),
       max(round(extract(epoch FROM now() - query_start)))
  FROM pg_stat_activity
 WHERE datname = current_database()
 GROUP BY state ORDER BY 2 DESC
"""

BUSY = """
SELECT pid,
       coalesce(nullif(application_name,''),'-') AS app,
       round(extract(epoch FROM now() - query_start)) AS secs,
       coalesce(wait_event_type,'-') || '/' || coalesce(wait_event,'-') AS waiting,
       left(regexp_replace(query, '\\s+', ' ', 'g'), 48)
  FROM pg_stat_activity
 WHERE datname = current_database()
   AND pid <> pg_backend_pid()
   AND state <> 'idle'
 ORDER BY 3 DESC NULLS LAST LIMIT 12
"""

UNGRANTED = """
SELECT l.pid, l.locktype, l.mode,
       coalesce(c.relname, '-') AS rel
  FROM pg_locks l LEFT JOIN pg_class c ON c.oid = l.relation
 WHERE NOT l.granted LIMIT 12
"""


def timed(cur, sql, fetch="all", guard=True):
    """Run sql, by default under GUARD. Returns (secs, rows|None, err|None).

    `guard=False` exists because of a defect in the 10-07 run of this
    file: GUARD sets statement_timeout and lock_timeout, and it was
    prefixed onto the SETTINGS probe as well, so the line printed under
    the heading "INHERITED" reported GUARD's own values — 1min and 5s —
    and told us nothing about what the connection arrived with. The
    probe measured the instrument. Anything reading the server's own
    configuration must run before the guard touches it.
    """
    t0 = time.perf_counter()
    try:
        cur.execute((GUARD if guard else "") + sql)
        rows = cur.fetchall() if fetch == "all" else None
    except Exception as exc:                                  # noqa: BLE001
        return time.perf_counter() - t0, None, exc
    return time.perf_counter() - t0, rows, None


def clean(exc, password) -> str:
    msg = str(exc).strip().splitlines()[0]
    if password:
        msg = msg.replace(password, "<redacted>")
    return f"{type(exc).__name__}: {msg}"


def swap_port(url: str, port: int) -> str:
    u = urlparse(url)
    netloc = u.netloc
    at = netloc.rfind("@")
    creds = netloc[:at + 1] if at >= 0 else ""
    return urlunparse(u._replace(netloc=f"{creds}{u.hostname}:{port}"))


def _load_database_url() -> "str | None":
    """Same fallback as apply_migration.py: this repo has no .env of its
    own, the ingestion repo next door does. Run from either directory and
    get the same endpoint, because a diagnostic that reads a DIFFERENT
    credential than the thing it is diagnosing proves nothing.

    The value is never printed. Only host, port and user are.
    """
    url = os.environ.get("DATABASE_URL")
    if url:
        return url
    from pathlib import Path
    here = Path(__file__).resolve().parent
    for candidate in (here / ".env",
                      here.parent / "satellite-platform-ingestion" / ".env"):
        if not candidate.exists():
            continue
        for line in candidate.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if line.startswith("DATABASE_URL="):
                return line.split("=", 1)[1].strip().strip('"').strip("'")
    return None


def run(port: int, url: str) -> None:
    dsn = swap_port(url, port)
    u = urlparse(dsn)
    pw = u.password
    label = {6543: "transaction pooler", 5432: "session pooler"}.get(port, "")
    print(f"\n{'=' * 68}")
    print(f"port {port}  {label}   {u.hostname}")
    print("=" * 68)

    t0 = time.perf_counter()
    try:
        conn = psycopg2.connect(dsn, connect_timeout=15)
    except Exception as exc:                                  # noqa: BLE001
        print(f"  connect FAILED after {time.perf_counter()-t0:.1f}s")
        print(f"    {clean(exc, pw)}")
        return
    print(f"  connected in {time.perf_counter()-t0:.2f}s")
    conn.autocommit = True                 # each probe stands alone

    with conn.cursor() as cur:
        # ── what budget did this connection INHERIT? ──────────────────
        s, rows, err = timed(cur, SETTINGS, guard=False)   # see timed()
        if err:
            print(f"  settings    FAILED {s:6.2f}s  {clean(err, pw)}")
        else:
            who, st, lt, idle, pid, ver = rows[0]
            print(f"  user={who}  backend_pid={pid}  server={ver}")
            print(f"  INHERITED statement_timeout = {st}")
            print(f"            lock_timeout      = {lt}")
            print(f"            idle_in_txn       = {idle}")
            print("  (probes below run under statement_timeout=60s, "
                  "lock_timeout=5s)")

        for name, sql in (("SELECT 1", "SELECT 1"),
                          ("pg_class count", RELCOUNT),
                          ("to_regclass  (what the test SHOULD run)", CATALOG),
                          ("information_schema.tables  (the suspect)",
                           INFO_SCHEMA)):
            s, rows, err = timed(cur, sql)
            if err:
                print(f"  {name:<42} {s:7.2f}s  {clean(err, pw)}")
            else:
                print(f"  {name:<42} {s:7.2f}s  -> {rows[0][0]}")

        # ── is anything else in there, and is anything blocked? ───────
        s, rows, err = timed(cur, ACTIVITY)
        print(f"\n  pg_stat_activity ({s:.2f}s):")
        if err:
            print(f"    {clean(err, pw)}")
        else:
            for state, n, oldest in rows:
                print(f"    {str(state):<22} {n:>4}   oldest query {oldest}s")

        s, rows, err = timed(cur, BUSY)
        if not err and rows:
            print("  non-idle backends:")
            for pid, app, secs, waiting, q in rows:
                print(f"    pid {pid:<8} {app[:18]:<18} {str(secs):>6}s "
                      f"{waiting:<22} {q}")
        elif not err:
            print("  non-idle backends: none")

        s, rows, err = timed(cur, UNGRANTED)
        if not err:
            if rows:
                print("  LOCKS WAITING (not granted):")
                for pid, lt_, mode, rel in rows:
                    print(f"    pid {pid:<8} {lt_:<12} {mode:<24} {rel}")
            else:
                print("  locks waiting: none")

        # ── can 021's most lock-hungry step even get its lock? ────────
        # The FK to organizations needs ShareRowExclusiveLock on it. This
        # probe asks for exactly that and rolls back, so it proves the
        # lock is obtainable without creating anything. lock_timeout
        # above means "blocked" comes back as an error in 5s, not a hang.
        print("\n  021's FK lock on organizations:")
        conn.autocommit = False
        t0 = time.perf_counter()
        try:
            cur.execute("SET lock_timeout='5s'")
            cur.execute("LOCK TABLE organizations IN SHARE ROW EXCLUSIVE MODE")
            print(f"    OBTAINABLE in {time.perf_counter()-t0:.2f}s "
                  "— lock contention is not the blocker")
        except Exception as exc:                              # noqa: BLE001
            print(f"    FAILED after {time.perf_counter()-t0:.2f}s  "
                  f"{clean(exc, pw)}")
        finally:
            conn.rollback()

    conn.close()


def sample(port: int, url: str, n: int) -> None:
    """Connect n times and report each handshake. Nothing else.

    One failed connect is one sample. 6543 is the endpoint the nightly
    import and check_pipeline.py use, so whether it fails ALWAYS or
    SOMETIMES is the difference between a broken pipeline and a flaky
    one, and that question is answered by repetition, not by reasoning.
    """
    dsn = swap_port(url, port)
    pw = urlparse(dsn).password
    print(f"\nport {port} — {n} connect attempts")
    ok = 0
    for i in range(1, n + 1):
        t0 = time.perf_counter()
        try:
            psycopg2.connect(dsn, connect_timeout=20).close()
        except Exception as exc:                              # noqa: BLE001
            print(f"  {i:>2}  {time.perf_counter()-t0:6.2f}s  FAIL  "
                  f"{clean(exc, pw)}")
            continue
        ok += 1
        print(f"  {i:>2}  {time.perf_counter()-t0:6.2f}s  ok")
    print(f"  {ok}/{n} succeeded")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", type=int, action="append",
                    help="only this port; repeatable. Default: 6543 then 5432")
    ap.add_argument("--repeat", type=int, metavar="N",
                    help="only sample the CONNECT handshake, N times per "
                         "port, and report each one")
    args = ap.parse_args()

    url = _load_database_url()
    if not url:
        print("DATABASE_URL is not set, and no DATABASE_URL= line was "
              "found in the ingestion repo's .env.")
        return 1

    ports = args.port or [6543, 5432]

    if args.repeat:
        for port in ports:
            sample(port, url, args.repeat)
        return 0

    for port in ports:
        run(port, url)

    print("\nReading this:")
    print("  information_schema slow, to_regclass fast  -> my test is the")
    print("     bug (case A). Fix the fixture, not the database.")
    print("  both fast, FK lock FAILED                  -> contention (B).")
    print("  both fast, lock fine, cancels recur        -> the pooler (C);")
    print("     apply 021 from the SQL editor instead.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
