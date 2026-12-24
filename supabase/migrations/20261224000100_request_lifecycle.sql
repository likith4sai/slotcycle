-- Close only the chosen pending one-way request. Lock order matches approval.
create function sc_internal.close_sale_request(op text,sid uuid,actor uuid,target uuid,expected integer)
returns jsonb language plpgsql volatile security invoker set search_path='' as $$
declare
  unavailable constant jsonb := '{"ok":false,"code":"NO_LONGER_AVAILABLE"}';
  b private.bookings;
  l private.listings;
  p private.proposals;
  stamp timestamptz;
begin
  if op is null or op not in ('decline','retract') then return unavailable; end if;
  select x.* into b from private.bookings x
    join private.listings y on y.scope_id=x.scope_id and y.booking_id=x.id
    join private.proposals q on q.scope_id=y.scope_id and q.target_id=y.id
    where x.scope_id=sid and q.id=target and q.counter_id is null
      and actor=case when op='decline' then q.recipient_id else q.requester_id end
    for update of x;
  if not found then return unavailable; end if;
  select * into l from private.listings where scope_id=sid and booking_id=b.id
    and id=(select target_id from private.proposals where scope_id=sid and id=target)
    for update;
  if not found or l.state<>'active' or l.swap_preferences is not null then return unavailable; end if;
  select * into p from private.proposals where scope_id=sid and id=target and target_id=l.id
    and counter_id is null and state='pending' for update;
  if not found then return unavailable; end if;
  perform sc_internal.assert_actor(sid,actor);
  if p.version is distinct from expected or p.listing_version<>l.version then
    return '{"ok":false,"code":"STALE_VERSION"}';
  end if;
  stamp:=clock_timestamp();
  if stamp>=b.starts_at-interval '15 minutes' then
    perform sc_internal.close_pending(sid,l.id,'expired',stamp);
    update private.listings set state='expired',version=version+1 where scope_id=sid and id=l.id;
    return unavailable;
  end if;
  update private.proposals set state='closed',reason=case when op='decline' then 'declined' else 'withdrawn' end,
    version=version+1 where scope_id=sid and id=target returning * into strict p;
  perform sc_internal.record_transition(p,p.reason,stamp);
  return jsonb_build_object('ok',true,'status',p.reason,'proposal_id',p.id,'version',p.version);
end
$$;
revoke all on function sc_internal.close_sale_request(text,uuid,uuid,uuid,integer) from public,anon,authenticated;
grant execute on function sc_internal.close_sale_request(text,uuid,uuid,uuid,integer) to slotcycle_reservation;

create or replace function sc_internal.reservation_command(op text, sid uuid, actor uuid, target uuid,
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
  if op is null or op not in ('request','approve','confirm','cancel','decline','retract')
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
  if op in ('decline','retract') then
    result := sc_internal.close_sale_request(op,sid,actor,target,expected);
  else
    result := sc_internal.apply_offer(op,sid,actor,target,expected);
  end if;
  update private.receipts set response = result
    where scope_id = sid and actor_id = actor and command_key = token;
  if not found or result is null then raise exception 'Command receipt unavailable'; end if;
  return result;
end
$$;

create function api.decline_request(expected_scope uuid,expected_actor uuid,proposal_id uuid,expected_version integer,command_key uuid)
returns jsonb language sql volatile security invoker set search_path='' as $$
 select sc_internal.reservation_command('decline',expected_scope,expected_actor,proposal_id,expected_version,command_key)
$$;
revoke all on function api.decline_request(uuid,uuid,uuid,integer,uuid) from public,anon,authenticated;
grant execute on function api.decline_request(uuid,uuid,uuid,integer,uuid) to authenticated;

create function api.withdraw_request(expected_scope uuid,expected_actor uuid,proposal_id uuid,expected_version integer,command_key uuid)
returns jsonb language sql volatile security invoker set search_path='' as $$
 select sc_internal.reservation_command('retract',expected_scope,expected_actor,proposal_id,expected_version,command_key)
$$;
revoke all on function api.withdraw_request(uuid,uuid,uuid,integer,uuid) from public,anon,authenticated;
grant execute on function api.withdraw_request(uuid,uuid,uuid,integer,uuid) to authenticated;

create or replace function sc_internal.inventory_snapshot(sid uuid, actor uuid) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  ts timestamptz;
  result jsonb;
begin
  perform sc_internal.assert_actor(sid,actor);
  perform sc_internal.seed_wallet(sid,actor);
  perform sc_internal.seed_swap_wallet(sid,actor);
  ts := clock_timestamp();
  with inventory as (
    select b.*,l.id lid,l.total_paise,l.swap_preferences,
      coalesce(l.version,0)+case when h.expires_at <= ts then 1 else 0 end revision,
      case when l.state in ('removed','completed') then l.state
        when b.starts_at <= ts+interval '15 minutes' then 'expired'
        when l.state='held' and h.expires_at<=ts then 'active'
        when l.state is null or l.state='withdrawn' then 'available'
        else l.state end status,
      jsonb_build_object('title',b.title,'style',b.style,'theatre',b.theatre,
        'language',b.language,'format',b.format,'seats',b.seats,
        'startsAt',floor(extract(epoch from b.starts_at)*1000)::bigint) details
    from private.sample_shows b
    left join private.eligible_actors e on e.scope_id=b.scope_id and e.id=b.owner_id
    left join private.listings l on l.scope_id=b.scope_id and l.booking_id=b.id
    left join private.reservations h on h.scope_id=l.scope_id and l.id in (h.listing_id,h.counter_id) and h.status='held'
    where b.scope_id=sid and (e.id is not null or l.state in ('completed','removed'))
  ), items as (
    select *,details || jsonb_build_object('id',lid,'status',status,'version',revision,'swapPreferences',swap_preferences,
      'totalPaise',coalesce(total_paise,face_value_paise)) item from inventory
  ), activity as (
    select i.details || jsonb_build_object('id',p.id,'totalPaise',p.quoted_paise,
      'timeline',coalesce((select jsonb_agg(jsonb_build_object('action',e.action,'at',e.occurred_at)
        order by e.proposal_version) from private.events e
        where e.scope_id=p.scope_id and e.proposal_id=p.id),'[]'::jsonb),
      'owner',p.recipient_id=actor,'listing',p.target_id,'reservation',r.id,
      'reportListing',case when p.recipient_id=actor then p.counter_id else p.target_id end,
      'reportVersion',case when p.recipient_id=actor then z.revision else i.revision end,
      'counter',case when p.counter_id is not null then z.details || jsonb_build_object('id',p.counter_id,'totalPaise',z.face_value_paise) end,
      'version',coalesce(r.version,p.version),'expires',floor(extract(epoch from r.expires_at)*1000)::bigint,
      'status',case when r.expires_at<=ts and r.status='held' then 'expired'
        when p.state='pending' and (i.status='expired' or z.status='expired') then 'expired'
        else coalesce(r.status,p.reason,p.state) end) item,p.created_at,p.id
    from private.proposals p join items i on i.lid=p.target_id
    left join items z on z.lid=p.counter_id
    left join private.reservations r on r.scope_id=p.scope_id and r.proposal_id=p.id
    where p.scope_id=sid and actor in (p.recipient_id,p.requester_id)
  )
  select jsonb_build_object('serverTime',floor(extract(epoch from ts)*1000)::bigint,
    'wallet',coalesce((select jsonb_agg(item || jsonb_build_object('booking',id,'face',face_value_paise)
      order by starts_at,id) from items where owner_id=actor),'[]'::jsonb),
    'offers',coalesce((select jsonb_agg(item order by starts_at,total_paise,lid)
      from items where owner_id<>actor and status='active' and swap_preferences is null),'[]'::jsonb),
    'activity',coalesce((select jsonb_agg(item order by created_at desc,id) from activity),'[]'::jsonb))
    into result;
  return result;
end
$$;
