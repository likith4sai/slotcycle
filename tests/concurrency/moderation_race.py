"""Exercise a moderator removing one swap leg while the requester confirms."""
import json
import sys
from uuid import UUID, uuid4

from offer_race import authorize, compete, connect, member, one
from swap_race import command, invoke, listing


def contested(db, scope, identity, op, target, key):
    if op == "remove":
        return one(db, "select api.safety_command(%s,%s,'remove',%s,2,'misuse',%s)",
                   (scope, identity[0], target, key))
    return invoke(db, scope, identity, op, dict(id=str(target), version=1), key)


def run(db):
    scope = one(db, "select id from private.scopes where kind='shared'")
    owner, buyer, moderator = (member(db, scope) for _ in range(3))
    db.execute("insert into private.moderators(uid) values (%s)",
               (UUID(json.loads(moderator[1])["sub"]),))
    a, first = listing(db, scope, owner, 4, 18)
    b, second = listing(db, scope, buyer, 7, 21)
    proposal = command(db, scope, buyer, "propose",
                       dict(own=str(second), ownVersion=1, other=str(first), otherVersion=1))
    hold = command(db, scope, owner, "approve", dict(id=proposal["proposal_id"], version=1))
    rid = UUID(hold["reservation_id"])
    with db.transaction():
        authorize(db, buyer)
        assert one(db, "select api.safety_command(%s,%s,'report',%s,2,'misuse',%s)",
                   (scope, buyer[0], first, uuid4()))["ok"]
    report = one(db, "select id from private.reports where listing_id=%s", (first,))
    outcomes = compete(db, scope, a, [(moderator, "remove", report, uuid4()),
                                      (buyer, "confirm", rid, uuid4())], execute=contested)
    removed, completed = outcomes
    assert sum(bool(r["ok"]) for r in outcomes) == 1, outcomes
    states = dict(db.execute("select id,state from private.listings where id in (%s,%s)",
                             (first, second)).fetchall())
    active = one(db, "select count(*) from private.allocations where reservation_id=%s and released_at is null", (rid,))
    decision = one(db, "select decision from private.reports where id=%s", (report,))
    status = one(db, "select status from private.reservations where id=%s", (rid,))
    if removed["ok"]:
        assert active == 0 and decision == "remove" and status == "cancelled", outcomes
        assert states == {first: "removed", second: "active"}, states
    else:
        assert completed["status"] == "completed" and active == 2 and decision is None
        assert states == {first: "completed", second: "completed"}, states
        # A refresh cannot authorize retroactive removal either.
        with db.transaction():
            authorize(db, moderator)
            assert not one(db, "select api.safety_command(%s,%s,'remove',%s,3,'misuse',%s)",
                           (scope, moderator[0], report, uuid4()))["ok"]
    print("PASS: moderation vs confirmation, one winner, no partial swap, final status", status)


if __name__ == "__main__":
    if sys.argv[1:] != ["--disposable"] or not __debug__:
        raise SystemExit("Requires the isolated disposable database and assertions.")
    with connect() as connection:
        run(connection)
