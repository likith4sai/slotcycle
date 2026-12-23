"""Integration only. Run on an isolated, disposable SlotCycle Supabase stack.

Each contender uses its own connection and transaction. Test identities use
transaction-local PostgREST claims. Real guest JWTs are covered by local-offer.
"""
import json
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4, UUID

import psycopg

N = 100
NAME = "slotcycle-a09-" + uuid4().hex[:10]


def connect(worker=False):
    return psycopg.connect(host="127.0.0.1", port=54322, dbname="postgres",
                           user="postgres", password="postgres", autocommit=True,
                           application_name=NAME if worker else NAME + "-fixture",
                           options="-c statement_timeout=60000", connect_timeout=12)


def one(db, sql, args=()):
    return db.execute(sql, args).fetchone()[0]


def member(db, scope):
    uid, session, actor = uuid4(), uuid4(), uuid4()
    db.execute("insert into auth.users(id,is_anonymous) values (%s,false)", (uid,))
    db.execute("""insert into auth.sessions(id,user_id,created_at,updated_at)
                  values (%s,%s,now(),now())""", (session, uid))
    db.execute("""insert into private.actors(scope_id,id,uid,kind,persona)
                  values (%s,%s,%s,'shared','member')""", (scope, actor, uid))
    return actor, json.dumps(dict(role="authenticated", sub=str(uid), session_id=str(session),
                                  is_anonymous=False, app_metadata={"provider": "google"}))


def offer(db, scope, owner, seconds=7200):
    booking = one(db, """insert into private.bookings(scope_id,owner_id,starts_at,seat_count,face_value_paise)
                values (%s,%s,clock_timestamp()+make_interval(secs=>%s),2,50000) returning id""",
                  (scope, owner[0], seconds))
    listing = one(db, """insert into private.listings(scope_id,owner_id,booking_id,face_value_paise,total_paise)
                  values (%s,%s,%s,50000,45000) returning id""", (scope, owner[0], booking))
    return booking, listing


def authorize(db, identity):
    db.execute("set local role authenticated")
    one(db, "select set_config('request.jwt.claims',%s,true)", (identity[1],))


RPC = {"request": "request_offer", "approve": "approve_proposal",
       "cancel": "cancel_reservation", "confirm": "confirm_reservation"}


def invoke(db, scope, identity, op, target, key, version=1):
    return one(db, "select api." + RPC[op] + "(%s,%s,%s,%s::integer,%s)",
               (scope, identity[0], target, version, key))


def command(db, scope, identity, op, target, key=None, version=1):
    with db.transaction():
        authorize(db, identity)
        return invoke(db, scope, identity, op, target, key or uuid4(), version)


def compete(db, scope, booking, calls, *, wait_until=None, execute=invoke):
    """Hold the fixture booking until every backend is observed waiting.
    Connection errors and timeouts always fail the run. No automatic retries.
    """
    count = len(calls)
    start = threading.Barrier(count + 1, timeout=40)

    def contender(call):
        who, op, target, key = call
        try:
            with connect(worker=True) as conn, conn.transaction():
                authorize(conn, who)
                start.wait()
                return execute(conn, scope, who, op, target, key)
        except BaseException:
            start.abort()
            raise

    with ThreadPoolExecutor(max_workers=count) as pool:
        with db.transaction():
            db.execute("select id from private.bookings where scope_id=%s and id=%s for update",
                       (scope, booking))
            tasks = [pool.submit(contender, c) for c in calls]
            try:
                start.wait()
            except threading.BrokenBarrierError:
                for task in tasks:
                    if task.done() and task.exception() and not isinstance(task.exception(), threading.BrokenBarrierError):
                        raise task.exception()
                raise
            released = time.monotonic()
            while True:
                db.execute("select pg_stat_clear_snapshot()")
                active, waiting = db.execute("""
                    select count(*), count(*) filter (where wait_event_type='Lock')
                    from pg_stat_activity where application_name=%s and state='active'
                    """, (NAME,)).fetchone()
                if waiting == count:
                    break
                for task in tasks:
                    if task.done():
                        raise AssertionError(f"Contender ended before the lock gate: {task.result()}")
                if time.monotonic() - released > 25:
                    raise AssertionError(f"Only {waiting}/{count} backends reached the lock gate")
                time.sleep(0.01)
            if wait_until:
                assert one(db, "select clock_timestamp() < %s", (wait_until,)), "No pre-expiry overlap"
                db.execute("select pg_sleep_until(%s)", (wait_until,))
        results = [task.result() for task in tasks]
        print(f"Race calls={count} active_backends={active} lock_waiters={waiting} "
              f"transport_errors=0 retries=0 elapsed_ms={round((time.monotonic()-released)*1000)}")
        return results


def request(db, scope, buyer, listing):
    response = command(db, scope, buyer, "request", listing)
    assert response["status"] == "pending"
    return UUID(response["proposal_id"])


def approval_race(db, scope, owner, buyers):
    booking, listing = offer(db, scope, owner)
    requests = [request(db, scope, buyer, listing) for buyer in buyers]
    keys = [uuid4() for _ in buyers]
    assert len(set(requests)) == len(set(keys)) == N
    assert one(db, """select count(distinct requester_id) from private.proposals
                 where target_id=%s and state='pending'""", (listing,)) == N
    results = compete(db, scope, booking,
                      [(owner, "approve", p, k) for p, k in zip(requests, keys)])
    winner, = [i for i, r in enumerate(results) if r["ok"]]
    assert results[winner]["status"] == "held"
    assert results.count({"ok": False, "code": "NO_LONGER_AVAILABLE"}) == N - 1
    rid = UUID(results[winner]["reservation_id"])
    assert db.execute("""select count(*) filter (where state='approved'),
                        count(*) filter (where state='closed' and reason='conflict'),
                        count(*) filter (where state='pending')
                        from private.proposals where target_id=%s""", (listing,)).fetchone() == (1, 99, 0)
    assert db.execute("""select id,proposal_id,status from private.reservations where listing_id=%s""",
                      (listing,)).fetchall() == [(rid, requests[winner], "held")]
    assert db.execute("""select reservation_id,released_at from private.allocations where booking_id=%s""",
                      (booking,)).fetchall() == [(rid, None)]
    assert db.execute("""select count(*) filter (where action='approved'),
                               count(*) filter (where action='conflict')
                        from private.events where proposal_id=any(%s)""", (requests,)).fetchone() == (1, 99)
    assert one(db, """select count(*) from private.receipts where actor_id=%s and command_key=any(%s)
                      and response is not null""", (owner[0], keys)) == N
    print("PASS A09: one hold, one live allocation, one approval event, 99 conflicts, 0 pending, 100 receipts")
    assert command(db, scope, owner, "approve", requests[winner], keys[winner]) == results[winner]
    buyer = buyers[winner]
    assert command(db, scope, buyers[(winner + 1) % N], "confirm", rid)["code"] == "NO_LONGER_AVAILABLE"
    final = compete(db, scope, booking, [(owner, "cancel", rid, uuid4()), (buyer, "confirm", rid, uuid4())])
    success, = [r for r in final if r["ok"]]
    assert final.count({"ok": False, "code": "NO_LONGER_AVAILABLE"}) == 1
    assert success["status"] in ("cancelled", "completed")
    assert db.execute("""select status,released_at is null from private.reservations r
                         join private.allocations a on a.reservation_id=r.id where r.id=%s""",
                      (rid,)).fetchone() == (success["status"], success["status"] == "completed")
    assert one(db, """select count(*) from private.proposals where target_id=%s
                      and state='closed' and reason='conflict'""", (listing,)) == 99
    print("PASS: cancel vs confirm has one winner and no promoted requests")


def replay_race(db, scope, owner, buyer):
    booking, listing = offer(db, scope, owner)
    proposal = request(db, scope, buyer, listing)
    key = uuid4()
    same = (owner, "approve", proposal, key)
    first, second = compete(db, scope, booking, [same, same])
    assert first == second and first["status"] == "held"
    rid = UUID(first["reservation_id"])
    assert command(db, scope, owner, "cancel", rid, key)["code"] == "KEY_REUSED"
    assert command(db, scope, buyer, "confirm", rid, version=2)["code"] == "STALE_VERSION"
    confirm_key = uuid4()
    confirmed = command(db, scope, buyer, "confirm", rid, confirm_key)
    assert confirmed["status"] == "completed"
    # Simulate losing the successful response. Do not generate a new key.
    assert command(db, scope, buyer, "confirm", rid, confirm_key) == confirmed
    assert db.execute("""select count(distinct e.id),count(distinct a.recipient_id) from private.events e
                        join private.alerts a on e.scope_id=a.scope_id and e.id=a.event_id
                        where proposal_id=%s and action='completed'""", (proposal,)).fetchone() == (1, 2)
    assert one(db, """select count(*) from private.allocations where booking_id=%s
                   and released_at is null""", (booking,)) == 1
    print("PASS A14: simultaneous replay, key conflict, lost confirmation response, one event and two alerts")


def late_confirm(db, scope, owner, buyer):
    # The real cutoff is a few seconds away. No client clock or simulated time.
    booking, listing = offer(db, scope, owner, seconds=905)
    proposal = request(db, scope, buyer, listing)
    hold = command(db, scope, owner, "approve", proposal)
    rid = UUID(hold["reservation_id"])
    deadline = one(db, """select r.expires_at from private.reservations r
                       join private.bookings b on b.id=%s
                       where r.id=%s and r.expires_at=b.starts_at-interval '15 minutes'""", (booking, rid))
    result, = compete(db, scope, booking, [(buyer, "confirm", rid, uuid4())], wait_until=deadline)
    assert result["code"] == "HOLD_EXPIRED"
    assert db.execute("""select r.status,l.state,a.released_at >= r.expires_at from private.reservations r
                        join private.allocations a on a.reservation_id=r.id
                        join private.listings l on l.id=r.listing_id
                        where r.id=%s""", (rid,)).fetchone() == ("expired", "expired", True)
    print("PASS A11: confirmation queued before cutoff expired under lock, allocation released without Cron")


def watch_race(db, scope, owners, buyer):
    """Commit overlapping writes that cannot see each other. The next refresh must reconcile them."""
    day = one(db, "select (now() at time zone 'Asia/Kolkata')::date + 2")
    options = dict(movie="Last Mile", day=str(day), count=2, languages=["Telugu"], formats=["2D"],
                   cinemas=[], near="20:45", prefer="2D", max=70000, **{"from": "18:00", "to": "21:00"})

    def save(conn):
        return one(conn, "select api.watch_command(%s,%s,'save',%s::jsonb,%s)",
                   (scope, buyer[0], json.dumps({"criteria": options}), uuid4()))

    def publish(conn, owner, bid, total):
        return one(conn, "select api.publish_listing(%s,%s,%s,0,%s::int,%s)",
                   (scope, owner[0], bid, total, uuid4()))["listing_id"]

    def refresh():
        with db.transaction():
            authorize(db, buyer)
            return one(db, "select api.marketplace(%s,%s)", (scope, buyer[0]))

    # Two inclusive endpoints, then one minute late, one paise high and a larger bundle.
    cases = [("21:00", 70000, 2), ("18:00", 65000, 2), ("21:01", 60000, 2),
             ("19:00", 70001, 2), ("20:00", 50000, 3)]
    ids = []
    for i, (clock, total, qty) in enumerate(cases):
        bid = one(db, """insert into private.bookings
                  (scope_id,owner_id,starts_at,seat_count,face_value_paise,sample_slot,sample_block)
                  values (%s,%s,(%s::date+%s::time) at time zone 'Asia/Kolkata',%s,80000,4,%s)
                  returning id""", (scope, owners[i][0], day, clock, qty, i+100))
        if i == 0:
            with connect() as other, db.transaction(), other.transaction():
                authorize(db, buyer)
                authorize(other, owners[i])
                assert save(db)["ok"]
                ids.append(publish(other, owners[i], bid, total))
            assert one(db, "select count(*) from private.match_alerts where recipient_id=%s", (buyer[0],)) == 0
            assert len(refresh()["alerts"]) == 1
        else:
            with db.transaction():
                authorize(db, owners[i])
                ids.append(publish(db, owners[i], bid, total))

    result = refresh()
    watch, = result["watches"]
    assert [m["id"] for m in watch["matches"]] == ids[:2]
    assert len(refresh()["alerts"]) == 2
    with db.transaction():
        assert one(db, "select count(*) from private.proposals where target_id=any(%s)",
                   ([UUID(i) for i in ids],)) == 0
    # A newer watch revision must survive a handoff requested from an earlier revision.
    ref = {"id": watch["id"], "version": watch["version"]}
    with db.transaction():
        authorize(db, buyer)
        req = one(db, "select api.watch_command(%s,%s,'request',%s::jsonb,%s)",
                  (scope, buyer[0], json.dumps(dict(ref, listing=ids[0], listingVersion=1)), uuid4()))
        updated = one(db, "select api.watch_command(%s,%s,'save',%s::jsonb,%s)",
                      (scope, buyer[0], json.dumps(dict(ref, criteria=dict(options, max=65000))), uuid4()))
        assert updated["version"] == 2
    hold = command(db, scope, owners[0], "approve", UUID(req["proposal_id"]))
    done = command(db, scope, buyer, "confirm", UUID(hold["reservation_id"]))
    assert done["status"] == "completed"
    remaining, = refresh()["watches"]
    assert remaining["version"] == 2 and [m["id"] for m in remaining["matches"]] == [ids[1]]
    print("PASS: watch overlap, inclusive IST and price, ranking, exact seats, edited watch survives handoff")


def main():
    if sys.argv[1:] != ["--disposable"] or not __debug__:
        sys.exit("Use an isolated fresh stack with --disposable and Python assertions enabled.")
    with connect() as db:
        maximum = int(one(db, "show max_connections"))
        print("PostgreSQL max_connections =", maximum)
        assert maximum > N + 5, "This test needs 100 separate client connections plus service headroom"
        scope = one(db, "select id from private.scopes where kind='shared'")
        with db.transaction():
            owner = member(db, scope)
            buyers = [member(db, scope) for _ in range(N)]
        approval_race(db, scope, owner, buyers)
        replay_race(db, scope, owner, buyers[0])
        late_confirm(db, scope, owner, buyers[0])
        # A09 participants already have request and conflict alerts. Use a clean
        # inbox so this scenario can assert the total, including unexpected alerts.
        with db.transaction():
            members = [member(db, scope) for _ in range(6)]
        watch_race(db, scope, members[:5], members[5])


if __name__ == "__main__":
    main()
