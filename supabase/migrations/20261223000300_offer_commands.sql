-- Every entry point derives identity from Auth. The supplied scope and actor
-- are preconditions so a delayed request cannot act under a new guest persona.
create function sc_internal.assert_actor(sid uuid, actor uuid) returns void
language plpgsql volatile security invoker set search_path = '' as $$
begin
  -- Shared scopes are permanent. Only a guest reset/switch needs a scope lock.
  perform 1 from private.scopes s where s.id = sid and s.kind = 'demo' for share;
  if not exists (
    select from private.actors a join private.scopes s on s.id = a.scope_id
    where a.scope_id = sid and a.id = actor and a.uid = sc_internal.caller_id()
      and a.persona = coalesce(s.active_persona, 'member')
  ) then raise exception 'Session unavailable' using errcode = '42501'; end if;
end
$$;

create function sc_internal.record_transition(p private.proposals, action_name text, at_time timestamptz)
returns void language plpgsql volatile security invoker set search_path = '' as $$
declare eid uuid;
begin
  insert into private.events(scope_id,proposal_id,proposal_version,action,occurred_at)
    values (p.scope_id,p.id,p.version,action_name,at_time) returning id into eid;
  insert into private.alerts(scope_id,event_id,recipient_id)
    select p.scope_id,eid,p.requester_id where action_name <> 'requested'
    union all
    select p.scope_id,eid,p.recipient_id where action_name not in ('conflict','changed');
end
$$;

-- Only the caller holding the booking and listing locks invokes these helpers.
create function sc_internal.close_pending(sid uuid, lid uuid, reason_code text, at_time timestamptz)
returns void language sql volatile security invoker set search_path = '' as $$
  with closed as (
    update private.proposals set state = 'closed', reason = reason_code, version = version+1
    where scope_id = sid and target_id = lid and state = 'pending'
    returning scope_id,id,version,requester_id
  ), logged as (
    insert into private.events(scope_id,proposal_id,proposal_version,action,occurred_at)
    select scope_id,id,version,reason_code,at_time from closed returning scope_id,id,proposal_id
  )
  insert into private.alerts(scope_id,event_id,recipient_id)
    select e.scope_id,e.id,c.requester_id from logged e join closed c
      on c.scope_id = e.scope_id and c.id = e.proposal_id
$$;

create function sc_internal.finish_hold(h private.reservations, outcome text,
  decision timestamptz, cutoff timestamptz) returns jsonb
language plpgsql volatile security invoker set search_path = '' as $$
declare
  p private.proposals;
  listing_version integer;
begin
  update private.reservations set status = outcome, ended_at = decision, version = version+1
    where scope_id = h.scope_id and id = h.id and status = 'held' returning * into strict h;
  if outcome <> 'completed' then
    update private.allocations set released_at = decision
      where scope_id = h.scope_id and reservation_id = h.id and released_at is null;
  end if;
  update private.listings set version = version+1, state = case
      when outcome = 'completed' then 'completed'
      when decision < cutoff then 'active' else 'expired' end
    where scope_id = h.scope_id and id = h.listing_id and state = 'held'
    returning version into strict listing_version;
  update private.proposals set version = version+1,
      state = case when outcome = 'completed' then 'completed' else 'closed' end,
      reason = nullif(outcome,'completed')
    where scope_id = h.scope_id and id = h.proposal_id and state = 'approved'
    returning * into strict p;
  perform sc_internal.record_transition(p,outcome,decision);
  return jsonb_build_object('ok',outcome <> 'expired','reservation_id',h.id,'status',outcome,
    'version',h.version,'listing_version',listing_version,'ended_at',decision)
    || case when outcome = 'expired' then '{"code":"HOLD_EXPIRED"}'::jsonb else '{}'::jsonb end;
end
$$;

-- Return current status separately from historical command receipts.
create function sc_internal.offer_view(sid uuid, actor uuid, rid uuid) returns jsonb
language plpgsql volatile security invoker set search_path = '' as $$
declare
  l private.listings;
  b private.bookings;
  h private.reservations;
  holder uuid;
  ts timestamptz;
begin
  if rid is not null then
    select r.* into h from private.reservations r join private.proposals p
      on p.scope_id = r.scope_id and p.id = r.proposal_id
      where r.scope_id = sid and r.id = rid and actor in (p.requester_id,p.recipient_id);
    if not found then return '{"ok":false,"code":"NO_LONGER_AVAILABLE"}'; end if;
    ts := clock_timestamp();
    return jsonb_build_object('ok',true,'reservation_id',h.id,'version',h.version,
      'status',case when h.status = 'held' and ts >= h.expires_at then 'expired' else h.status end,
      'expires_at',h.expires_at,'server_time',ts);
  end if;

  -- One deterministic fixture key per private demo. An existing demo never
  -- gets a new offer merely because its first offer was completed or expired.
  select id into holder from private.actors where scope_id = sid and kind = 'demo' and persona = 'holder';
  if not found then raise exception 'Demo unavailable' using errcode = '42501'; end if;
  insert into private.bookings(scope_id,id,owner_id,starts_at,seat_count,face_value_paise)
    values (sid,sid,holder,clock_timestamp()+interval '2 hours',2,50000)
    on conflict (scope_id,id) do nothing;
  if found then
    insert into private.listings(scope_id,booking_id,owner_id,face_value_paise,total_paise)
      values (sid,sid,holder,50000,45000);
  end if;
  select * into strict b from private.bookings where scope_id = sid and id = sid for share;
  select * into strict l from private.listings where scope_id = sid and booking_id = b.id;
  select * into h from private.reservations where scope_id = sid and listing_id = l.id and status = 'held';
  ts := clock_timestamp();
  return jsonb_build_object('ok',true,'listing_id',l.id,'version',case
      when l.state = 'held' and ts >= h.expires_at then l.version+1 else l.version end,'total_paise',l.total_paise,
    'seat_count',b.seat_count,'starts_at',b.starts_at,'server_time',ts,'status',case
      when l.state = 'completed' then 'completed'
      when ts >= b.starts_at - interval '15 minutes' then 'expired'
      when l.state = 'held' and ts >= h.expires_at then 'active' else l.state end);
end
$$;

create function sc_internal.apply_offer(op text, sid uuid, actor uuid, target uuid, expected integer)
returns jsonb language plpgsql volatile security invoker set search_path = '' as $$
declare
  unavailable constant jsonb := '{"ok":false,"code":"NO_LONGER_AVAILABLE"}';
  stale constant jsonb := '{"ok":false,"code":"STALE_VERSION"}';
  lid uuid;
  b private.bookings;
  l private.listings;
  p private.proposals;
  h private.reservations;
  cutoff timestamptz;
  decision timestamptz;
  other_actor uuid;
  eligible boolean;
  result jsonb;
begin
  -- Discover immutable links without taking a lock on a proposal first.
  if op = 'request' then lid := target;
  elsif op = 'approve' then
    select target_id into lid from private.proposals
      where scope_id = sid and id = target and recipient_id = actor;
  else
    select r.listing_id into lid from private.reservations r join private.proposals q
      on q.scope_id = r.scope_id and q.id = r.proposal_id
      where r.scope_id = sid and r.id = target and
        (q.requester_id = actor or (op = 'cancel' and q.recipient_id = actor));
  end if;
  if lid is null then return unavailable; end if;

  -- All commands for this booking serialize here, including a fresh request.
  -- Subsequent READ COMMITTED statements see the winner after any lock wait.
  select x.* into b from private.bookings x join private.listings y
    on y.scope_id = x.scope_id and y.booking_id = x.id
    where y.scope_id = sid and y.id = lid for update of x;
  if not found then return unavailable; end if;
  select * into strict l from private.listings where scope_id = sid and id = lid
    and booking_id = b.id for update;
  if op = 'request' and b.owner_id = actor then return '{"ok":false,"code":"INELIGIBLE"}'; end if;
  perform id from private.proposals where scope_id = sid and target_id = lid
    and state in ('pending','approved') order by id for update;
  select * into h from private.reservations
    where scope_id = sid and listing_id = lid and status = 'held' for update;
  if (l.state = 'held') <> (h.id is not null) then
    raise exception 'Inconsistent listing and hold' using errcode = '23514';
  end if;
  if op = 'approve' then
    select * into strict p from private.proposals where scope_id = sid and id = target;
    other_actor := p.requester_id;
  elsif op = 'request' then
    other_actor := b.owner_id;
  else
    select q.* into strict p from private.proposals q join private.reservations r
      on r.scope_id = q.scope_id and r.proposal_id = q.id
      where r.scope_id = sid and r.id = target;
    other_actor := case when actor = p.requester_id then p.recipient_id else p.requester_id end;
  end if;
  perform sc_internal.assert_actor(sid,actor);
  eligible := exists (select from private.eligible_actors where scope_id = sid and id = other_actor);
  cutoff := b.starts_at - interval '15 minutes';
  decision := clock_timestamp();

  -- Expiry is a committed domain outcome. Do not throw after releasing a hold.
  if h.id is not null and decision >= h.expires_at then
    result := sc_internal.finish_hold(h,'expired',decision,cutoff);
    if op in ('confirm','cancel') and target = h.id then return result; end if;
    if op <> 'request' then return unavailable; end if;
    select * into strict l from private.listings where scope_id = sid and id = lid;
    decision := clock_timestamp();
  end if;
  if op in ('confirm','cancel') then
    if h.id is distinct from target then
      if exists (select from private.reservations where scope_id = sid and id = target and status = 'expired')
        then return '{"ok":false,"code":"HOLD_EXPIRED"}'; end if;
      return unavailable;
    end if;
    if expected <> h.version then return stale; end if;
    if op = 'confirm' and not eligible then return '{"ok":false,"code":"INELIGIBLE"}'; end if;
    return sc_internal.finish_hold(h,case when op = 'confirm' then 'completed' else 'cancelled' end,
      decision,cutoff);
  end if;

  if l.state <> 'active' then return unavailable; end if;
  if decision >= cutoff then
    update private.listings set state = 'expired', version = version+1 where scope_id = sid and id = lid;
    perform sc_internal.close_pending(sid,lid,'expired',decision);
    return unavailable;
  end if;
  if not eligible then return '{"ok":false,"code":"INELIGIBLE"}'; end if;
  if op = 'request' then
    if expected <> l.version then return stale; end if;
    select * into p from private.proposals where scope_id = sid and target_id = lid
      and requester_id = actor and state = 'pending';
    if not found then
      insert into private.proposals(scope_id,target_id,recipient_id,requester_id,listing_version,quoted_paise)
        values (sid,l.id,b.owner_id,actor,l.version,l.total_paise) returning * into p;
      perform sc_internal.record_transition(p,'requested',decision);
    elsif p.listing_version <> l.version or p.quoted_paise <> l.total_paise then
      return stale;
    end if;
    return jsonb_build_object('ok',true,'proposal_id',p.id,'version',p.version,'status','pending');
  end if;

  if p.state <> 'pending' then return unavailable; end if;
  if p.version <> expected then return stale; end if;
  if p.listing_version <> l.version or p.quoted_paise <> l.total_paise then
    update private.proposals set state = 'closed', reason = 'changed', version = version+1
      where scope_id = sid and id = p.id returning * into strict p;
    perform sc_internal.record_transition(p,'changed',decision);
    return stale;
  end if;
  insert into private.reservations(scope_id,proposal_id,listing_id,approved_at,expires_at)
    values (sid,p.id,lid,decision,least(decision+interval '5 minutes',cutoff)) returning * into h;
  insert into private.allocations(scope_id,reservation_id,listing_id,booking_id)
    values (sid,h.id,lid,b.id);
  update private.listings set state = 'held', version = version+1
    where scope_id = sid and id = lid returning * into strict l;
  update private.proposals set state = 'approved', version = version+1
    where scope_id = sid and id = p.id returning * into strict p;
  perform sc_internal.record_transition(p,'approved',decision);
  perform sc_internal.close_pending(sid,lid,'conflict',decision);
  return jsonb_build_object('ok',true,'reservation_id',h.id,'status','held',
    'version',h.version,'listing_version',l.version,'expires_at',h.expires_at,'server_time',decision);
end
$$;

revoke all on function sc_internal.assert_actor(uuid,uuid),
  sc_internal.record_transition(private.proposals,text,timestamptz),
  sc_internal.close_pending(uuid,uuid,text,timestamptz),
  sc_internal.finish_hold(private.reservations,text,timestamptz,timestamptz),
  sc_internal.offer_view(uuid,uuid,uuid), sc_internal.apply_offer(text,uuid,uuid,uuid,integer)
  from public, anon, authenticated;
grant execute on function sc_internal.assert_actor(uuid,uuid),
  sc_internal.record_transition(private.proposals,text,timestamptz),
  sc_internal.close_pending(uuid,uuid,text,timestamptz),
  sc_internal.finish_hold(private.reservations,text,timestamptz,timestamptz),
  sc_internal.offer_view(uuid,uuid,uuid), sc_internal.apply_offer(text,uuid,uuid,uuid,integer)
  to slotcycle_reservation;

create function sc_internal.reservation_command(op text, sid uuid, actor uuid, target uuid,
  expected integer, token uuid) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  payload jsonb;
  result jsonb;
  receipt private.receipts;
begin
  perform sc_internal.assert_actor(sid,actor);
  if op = 'demo' and target is null or op = 'status' and target is not null then
    return sc_internal.offer_view(sid,actor,target);
  end if;
  if op is null or op not in ('request','approve','confirm','cancel')
    or target is null or expected is null or expected < 1 or token is null then
    raise exception 'Invalid command' using errcode = '22023';
  end if;
  payload := jsonb_build_array(op,target,expected);
  insert into private.receipts(scope_id,actor_id,command_key,intent)
    values (sid,actor,token,payload) on conflict (scope_id,actor_id,command_key) do nothing;
  if not found then
    -- A concurrent insert waits for commit. Use a new snapshot after waiting.
    perform sc_internal.assert_actor(sid,actor);
    select * into strict receipt from private.receipts
      where scope_id = sid and actor_id = actor and command_key = token;
    if receipt.intent <> payload then return '{"ok":false,"code":"KEY_REUSED"}'; end if;
    return receipt.response;
  end if;
  result := sc_internal.apply_offer(op,sid,actor,target,expected);
  update private.receipts set response = result
    where scope_id = sid and actor_id = actor and command_key = token;
  if not found or result is null then raise exception 'Command receipt unavailable'; end if;
  return result;
end
$$;
grant create on schema sc_internal to slotcycle_reservation;
alter function sc_internal.reservation_command(text,uuid,uuid,uuid,integer,uuid) owner to slotcycle_reservation;
revoke create on schema sc_internal from slotcycle_reservation;
revoke all on function sc_internal.reservation_command(text,uuid,uuid,uuid,integer,uuid)
  from public, anon, authenticated;
grant execute on function sc_internal.reservation_command(text,uuid,uuid,uuid,integer,uuid) to authenticated;

create function api.demo_offer(expected_scope uuid, expected_actor uuid)
returns jsonb language sql volatile security invoker set search_path = '' as $$
  select sc_internal.reservation_command('demo',expected_scope,expected_actor,null,null,null)
$$;

create function api.reservation_status(expected_scope uuid, expected_actor uuid, reservation_id uuid)
returns jsonb language sql volatile security invoker set search_path = '' as $$
  select sc_internal.reservation_command('status',expected_scope,expected_actor,reservation_id,null,null)
$$;

create function api.request_offer(expected_scope uuid, expected_actor uuid, listing_id uuid, expected_version integer, command_key uuid)
returns jsonb language sql volatile security invoker set search_path = '' as $$
  select sc_internal.reservation_command('request',expected_scope,expected_actor,listing_id,expected_version,command_key)
$$;

create function api.approve_proposal(expected_scope uuid, expected_actor uuid, proposal_id uuid, expected_version integer, command_key uuid)
returns jsonb language sql volatile security invoker set search_path = '' as $$
  select sc_internal.reservation_command('approve',expected_scope,expected_actor,proposal_id,expected_version,command_key)
$$;

create function api.confirm_reservation(expected_scope uuid, expected_actor uuid, reservation_id uuid, expected_version integer, command_key uuid)
returns jsonb language sql volatile security invoker set search_path = '' as $$
  select sc_internal.reservation_command('confirm',expected_scope,expected_actor,reservation_id,expected_version,command_key)
$$;

create function api.cancel_reservation(expected_scope uuid, expected_actor uuid, reservation_id uuid, expected_version integer, command_key uuid)
returns jsonb language sql volatile security invoker set search_path = '' as $$
  select sc_internal.reservation_command('cancel',expected_scope,expected_actor,reservation_id,expected_version,command_key)
$$;

revoke all on function api.demo_offer(uuid,uuid),
  api.reservation_status(uuid,uuid,uuid),
  api.request_offer(uuid,uuid,uuid,integer,uuid),
  api.approve_proposal(uuid,uuid,uuid,integer,uuid),
  api.confirm_reservation(uuid,uuid,uuid,integer,uuid),
  api.cancel_reservation(uuid,uuid,uuid,integer,uuid)
  from public, anon, authenticated;
grant execute on function api.demo_offer(uuid,uuid),
  api.reservation_status(uuid,uuid,uuid),
  api.request_offer(uuid,uuid,uuid,integer,uuid),
  api.approve_proposal(uuid,uuid,uuid,integer,uuid),
  api.confirm_reservation(uuid,uuid,uuid,integer,uuid),
  api.cancel_reservation(uuid,uuid,uuid,integer,uuid)
  to authenticated;
