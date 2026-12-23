"""Two independent PostgreSQL transactions contend for a shared swap leg.
Run only on a fresh disposable SlotCycle Supabase stack, as in offer_race.py.
"""
import json
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

from offer_race import connect, one, member, authorize, NAME


def invoke(db, scope, identity, op, args, key):
    return one(db, "select api.swap_command(%s,%s,%s,%s::jsonb,%s)",
               (scope, identity[0], op, json.dumps(args), key))


def command(db, scope, identity, op, args):
    with db.transaction():
        authorize(db, identity)
        return invoke(db, scope, identity, op, args, uuid4())


def listing(db, scope, owner, slot, hour):
    booking = one(db, """insert into private.bookings(scope_id,owner_id,sample_slot,starts_at,
        seat_count,face_value_paise,sample_block)
        values(%s,%s,%s,((current_date+1)::timestamp+make_interval(hours=>%s))
        at time zone 'Asia/Kolkata',2,48000,nextval('private.sample_blocks')) returning id""",
                  (scope, owner[0], slot, hour))
    lid = one(db, """insert into private.listings(scope_id,booking_id,owner_id,
        face_value_paise,total_paise,swap_preferences)
        values(%s,%s,%s,48000,48000,'{"from":"00:00","to":"23:59","near":"","cinemas":[]}')
        returning id""", (scope, booking, owner[0]))
    return booking, lid


def run():
    if sys.argv[1:] != ["--disposable"]:
        raise SystemExit("Use only an isolated disposable Supabase stack.")
    with connect() as db:
        scope = one(db, "select id from private.scopes where kind='shared'")
        a, b, c = (member(db, scope) for _ in range(3))
        ab, al = listing(db, scope, a, 7, 17)
        bb, bl = listing(db, scope, b, 4, 20)
        cb, cl = listing(db, scope, c, 7, 17)
        proposals = [
            command(db, scope, a, "propose", dict(own=str(al), ownVersion=1, other=str(bl), otherVersion=1)),
            command(db, scope, c, "propose", dict(own=str(cl), ownVersion=1, other=str(bl), otherVersion=1)),
        ]
        assert all(p["status"] == "pending" for p in proposals), proposals
        barrier = threading.Barrier(3, timeout=20)

        def approve(p):
            try:
                with connect(worker=True) as worker, worker.transaction():
                    authorize(worker, b)
                    barrier.wait()
                    return invoke(worker, scope, b, "approve", dict(id=p["proposal_id"], version=1), uuid4())
            except BaseException:
                barrier.abort()
                raise

        with ThreadPoolExecutor(max_workers=2) as pool:
            with db.transaction():
                db.execute("select id from private.bookings where scope_id=%s and id=%s for update", (scope, bb))
                futures = [pool.submit(approve, p) for p in proposals]
                barrier.wait()
                deadline = time.monotonic() + 20
                while time.monotonic() < deadline:
                    db.execute("select pg_stat_clear_snapshot()")
                    waiting = one(db, """select count(*) from pg_stat_activity
                        where application_name=%s and wait_event_type='Lock'""", (NAME,))
                    if waiting == 2:
                        break
                    time.sleep(.05)
                else:
                    raise AssertionError("Both workers did not reach real lock contention")
            results = [f.result(timeout=35) for f in futures]
        assert sum(r.get("status") == "held" for r in results) == 1, results
        assert sum(r.get("code") in ("NO_LONGER_AVAILABLE", "STALE_VERSION") for r in results) == 1, results
        held = one(db, """select count(*) from private.allocations
            where scope_id=%s and booking_id in (%s,%s,%s) and released_at is null""", (scope, ab, bb, cb))
        assert held == 2, held
        states = db.execute("select state,count(*) from private.listings where scope_id=%s and id in (%s,%s,%s) group by state",
                            (scope, al, bl, cl)).fetchall()
        assert dict(states) == {"held": 2, "active": 1}, states
        states = db.execute("""select state,count(*) from private.proposals
            where scope_id=%s and id in (%s::uuid,%s::uuid) group by state""",
                            (scope, proposals[0]["proposal_id"], proposals[1]["proposal_id"])).fetchall()
        assert dict(states) == {"approved": 1, "closed": 1}, states
        print("PASS: 2 observed lock waits, 1 winning swap, 2 allocations, 1 free leg, 0 unresolved proposals")


if __name__ == "__main__":
    run()
