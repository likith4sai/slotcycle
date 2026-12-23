-- Only trusted, indivisible demo bundles can enter the sample market.
-- Slot 1 is the original Phase 4A demo booking (its ID equals the scope).
alter table private.bookings add column sample_slot smallint check (sample_slot between 2 and 6),
  add column sample_block bigint,
  add unique (scope_id,owner_id,sample_slot);
create sequence private.sample_blocks;
revoke all on sequence private.sample_blocks from public, anon, authenticated;
grant usage on sequence private.sample_blocks to slotcycle_reservation;
grant update (total_paise) on private.listings to slotcycle_reservation;

-- Keep film, venue and seat labels out of client writes. All sample rows
-- are contiguous and in one block. Shared members get distinct blocks.
create view private.sample_shows with (security_invoker = true) as
select b.scope_id,b.id,b.owner_id,b.starts_at,b.seat_count,b.face_value_paise,
  c.title,c.style,c.theatre,c.language,c.format,
  array(select coalesce('B'||b.sample_block||' · ','')||c.row_name||(c.first_seat+i)
        from generate_series(0,b.seat_count-1) i order by i) seats
from private.bookings b
join (values
  (1,'River Lights','tide','Lake Cinema, Jubilee Hills','Telugu','2D','G',8),
  (2,'Solar Drift','orbit','North Star, Kondapur','English','3D','J',12),
  (3,'Wild Bloom','garden','Iris Screens, Gachibowli','Hindi','2D','H',1),
  (4,'Last Mile','road','City Cinema, Madhapur','Telugu','2D','D',8),
  (5,'Solar Drift','orbit','Lake Cinema, Jubilee Hills','English','3D','F',3),
  (6,'River Lights','tide','Iris Screens, Gachibowli','Telugu','2D','C',6)
) c(slot,title,style,theatre,language,format,row_name,first_seat)
on c.slot=case when b.id=b.scope_id then 1 else b.sample_slot end;
revoke all on private.sample_shows from public, anon, authenticated;
grant select on private.sample_shows to slotcycle_reservation;

create function sc_internal.seed_wallet(sid uuid, actor uuid) returns void
language plpgsql volatile security invoker set search_path = '' as $$
declare
  holder uuid;
  seeker uuid;
  block_id bigint;
  day_start timestamptz := (date_trunc('day',clock_timestamp() at time zone 'Asia/Kolkata')
    + interval '1 day') at time zone 'Asia/Kolkata';
begin
  if exists (select from private.bookings where scope_id=sid and owner_id=actor and sample_slot is not null)
    then return; end if;
  select id into holder from private.actors where scope_id=sid and persona='holder';
  if found then
    select id into strict seeker from private.actors where scope_id=sid and persona='seeker';
    perform sc_internal.offer_view(sid,actor,null);
  else
    holder := actor;
    block_id := nextval('private.sample_blocks');
  end if;
  -- Only a newly inserted booking may create an initial listing. A later
  -- visit cannot undo a withdrawal or replenish a completed booking.
  with seeded as (
    insert into private.bookings(scope_id,owner_id,sample_slot,starts_at,seat_count,face_value_paise,sample_block)
    select sid,who,slot,day_start+offset_time,qty,face,block_id from (values
      (holder,2,interval '19 hours 30 minutes',1,35000),
      (holder,3,interval '15 hours 15 minutes',3,75000),
      (holder,4,interval '20 hours 45 minutes',2,48000),
      (seeker,5,interval '37 hours',2,70000),
      (seeker,6,interval '41 hours 30 minutes',1,27000)
    ) v(who,slot,offset_time,qty,face)
    where who is not null order by slot
    on conflict (scope_id,owner_id,sample_slot) do nothing returning *
  )
  insert into private.listings(scope_id,booking_id,owner_id,face_value_paise,total_paise)
    select sid,id,owner_id,face_value_paise,face_value_paise from seeded
    where seeker is not null and sample_slot in (2,5);
end
$$;

-- One consistent snapshot. Only owners see booking IDs and face values.
-- Pending requests and live holds are visible only to their participants.
create function sc_internal.marketplace(sid uuid, actor uuid) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  ts timestamptz;
  result jsonb;
begin
  perform sc_internal.assert_actor(sid,actor);
  perform sc_internal.seed_wallet(sid,actor);
  ts := clock_timestamp();
  with inventory as (
    select b.*,l.id lid,l.total_paise,
      coalesce(l.version,0)+case when h.expires_at <= ts then 1 else 0 end revision,
      case when l.state='completed' then 'completed'
        when b.starts_at <= ts+interval '15 minutes' then 'expired'
        when l.state='held' and h.expires_at<=ts then 'active'
        when l.state is null or l.state='withdrawn' then 'available'
        else l.state end status,
      jsonb_build_object('title',b.title,'style',b.style,'theatre',b.theatre,
        'language',b.language,'format',b.format,'seats',b.seats,
        'startsAt',floor(extract(epoch from b.starts_at)*1000)::bigint) details
    from private.sample_shows b
    join private.eligible_actors e on e.scope_id=b.scope_id and e.id=b.owner_id
    left join private.listings l on l.scope_id=b.scope_id and l.booking_id=b.id
    left join private.reservations h on h.scope_id=l.scope_id and h.listing_id=l.id and h.status='held'
    where b.scope_id=sid
  ), items as (
    select *,details || jsonb_build_object('id',lid,'status',status,'version',revision,
      'totalPaise',coalesce(total_paise,face_value_paise)) item from inventory
  ), activity as (
    select i.details || jsonb_build_object('id',p.id,'totalPaise',p.quoted_paise,
      'owner',p.recipient_id=actor,'listing',p.target_id,'reservation',r.id,
      'version',coalesce(r.version,p.version),'expires',floor(extract(epoch from r.expires_at)*1000)::bigint,
      'status',case when r.expires_at<=ts and r.status='held' then 'expired'
        when p.state='pending' and i.status='expired' then 'expired'
        else coalesce(r.status,p.reason,p.state) end) item,p.created_at,p.id
    from private.proposals p join items i on i.lid=p.target_id
    left join private.reservations r on r.scope_id=p.scope_id and r.proposal_id=p.id
    where p.scope_id=sid and actor in (p.recipient_id,p.requester_id)
  )
  select jsonb_build_object('serverTime',floor(extract(epoch from ts)*1000)::bigint,
    'wallet',coalesce((select jsonb_agg(item || jsonb_build_object('booking',id,'face',face_value_paise)
      order by starts_at,id) from items where owner_id=actor),'[]'::jsonb),
    'offers',coalesce((select jsonb_agg(item order by starts_at,total_paise,lid)
      from items where owner_id<>actor and status='active'),'[]'::jsonb),
    'activity',coalesce((select jsonb_agg(item order by created_at desc,id) from activity),'[]'::jsonb))
    into result;
  return result;
end
$$;

alter table private.proposals drop constraint proposals_reason_check,
  add constraint proposals_reason_check check (reason in ('conflict','expired','cancelled','changed','withdrawn'));
alter table private.events drop constraint events_action_check,
  add constraint events_action_check check (action in
    ('requested','approved','conflict','completed','cancelled','expired','changed','withdrawn'));

create function sc_internal.apply_listing(op text, sid uuid, actor uuid, bid uuid,
  expected integer, amount integer) returns jsonb
language plpgsql volatile security invoker set search_path = '' as $$
declare
  b private.bookings;
  l private.listings;
  h private.reservations;
  decision timestamptz;
  cutoff timestamptz;
  unavailable constant jsonb := '{"ok":false,"code":"NO_LONGER_AVAILABLE"}';
begin
  -- Use the same lock order as approval. Never edit or withdraw a live hold.
  select * into b from private.bookings where scope_id=sid and id=bid and owner_id=actor
    and (sample_slot is not null or id=sid) for update;
  if not found then return unavailable; end if;
  select * into l from private.listings where scope_id=sid and booking_id=bid for update;
  if l.id is not null then
    perform id from private.proposals where scope_id=sid and target_id=l.id
      and state in ('pending','approved') order by id for update;
    select * into h from private.reservations where scope_id=sid and listing_id=l.id and status='held' for update;
  end if;
  perform sc_internal.assert_actor(sid,actor);
  cutoff := b.starts_at - interval '15 minutes';
  decision := clock_timestamp();
  if l.state='held' then
    if h.id is null or decision<h.expires_at then return unavailable; end if;
    perform sc_internal.finish_hold(h,'expired',decision,cutoff);
    select * into strict l from private.listings where scope_id=sid and booking_id=bid;
    decision := clock_timestamp();
  end if;
  if decision>=cutoff then
    if l.state='active' then
      update private.listings set state='expired',version=version+1 where scope_id=sid and id=l.id;
      perform sc_internal.close_pending(sid,l.id,'expired',decision);
    end if;
    return unavailable;
  end if;
  if expected<>coalesce(l.version,0) then return '{"ok":false,"code":"STALE_VERSION"}'; end if;
  if op<>'withdraw' and (amount<1 or amount>b.face_value_paise) then
    return '{"ok":false,"code":"INVALID_PRICE"}';
  end if;
  if op='publish' then
    if l.id is null then
      insert into private.listings(scope_id,booking_id,owner_id,face_value_paise,total_paise)
        values (sid,bid,actor,b.face_value_paise,amount) returning * into strict l;
    elsif l.state='withdrawn' then
      update private.listings set state='active',version=version+1,total_paise=amount
        where scope_id=sid and id=l.id returning * into strict l;
    else return unavailable;
    end if;
  elsif l.state is distinct from 'active' then return unavailable;
  elsif op='withdraw' or amount<>l.total_paise then
    perform sc_internal.close_pending(sid,l.id,case when op='withdraw' then 'withdrawn' else 'changed' end,decision);
    update private.listings set state=case when op='withdraw' then 'withdrawn' else 'active' end,
      total_paise=coalesce(amount,total_paise),version=version+1
      where scope_id=sid and id=l.id returning * into strict l;
  end if;
  return jsonb_build_object('ok',true,'listing_id',l.id,'version',l.version,'status',l.state,'totalPaise',l.total_paise);
end
$$;

create function sc_internal.listing_command(op text, sid uuid, actor uuid, bid uuid,
  expected integer, amount integer, token uuid) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  payload jsonb;
  receipt private.receipts;
  result jsonb;
begin
  perform sc_internal.assert_actor(sid,actor);
  if op is null or op not in ('publish','revise','withdraw') or bid is null or expected is null
    or expected<0 or token is null or (op='withdraw')<>(amount is null) then
    raise exception 'Invalid command' using errcode='22023';
  end if;
  payload := jsonb_build_array(op,bid,expected,amount);
  insert into private.receipts(scope_id,actor_id,command_key,intent) values (sid,actor,token,payload)
    on conflict (scope_id,actor_id,command_key) do nothing;
  if not found then
    perform sc_internal.assert_actor(sid,actor);
    select * into strict receipt from private.receipts
      where scope_id=sid and actor_id=actor and command_key=token;
    if receipt.intent<>payload then return '{"ok":false,"code":"KEY_REUSED"}'; end if;
    return receipt.response;
  end if;
  result := sc_internal.apply_listing(op,sid,actor,bid,expected,amount);
  update private.receipts set response=result
    where scope_id=sid and actor_id=actor and command_key=token;
  if not found or result is null then raise exception 'Command receipt unavailable'; end if;
  return result;
end
$$;

grant create on schema sc_internal to slotcycle_reservation;
alter function sc_internal.marketplace(uuid,uuid) owner to slotcycle_reservation;
alter function sc_internal.listing_command(text,uuid,uuid,uuid,integer,integer,uuid) owner to slotcycle_reservation;
revoke create on schema sc_internal from slotcycle_reservation;
revoke all on function sc_internal.marketplace(uuid,uuid),sc_internal.seed_wallet(uuid,uuid),
  sc_internal.apply_listing(text,uuid,uuid,uuid,integer,integer),
  sc_internal.listing_command(text,uuid,uuid,uuid,integer,integer,uuid) from public, anon, authenticated;
grant execute on function sc_internal.seed_wallet(uuid,uuid),
  sc_internal.apply_listing(text,uuid,uuid,uuid,integer,integer) to slotcycle_reservation;
grant execute on function sc_internal.marketplace(uuid,uuid),
  sc_internal.listing_command(text,uuid,uuid,uuid,integer,integer,uuid) to authenticated;

create function api.marketplace(expected_scope uuid, expected_actor uuid)
returns jsonb language sql volatile security invoker set search_path = '' as $$
  select sc_internal.marketplace(expected_scope,expected_actor)
$$;
create function api.publish_listing(expected_scope uuid,expected_actor uuid,booking_id uuid,
  expected_version integer,total_paise integer,command_key uuid)
returns jsonb language sql volatile security invoker set search_path = '' as $$
  select sc_internal.listing_command('publish',expected_scope,expected_actor,booking_id,
    expected_version,total_paise,command_key)
$$;
create function api.revise_listing(expected_scope uuid,expected_actor uuid,booking_id uuid,
  expected_version integer,total_paise integer,command_key uuid)
returns jsonb language sql volatile security invoker set search_path = '' as $$
  select sc_internal.listing_command('revise',expected_scope,expected_actor,booking_id,
    expected_version,total_paise,command_key)
$$;
create function api.withdraw_listing(expected_scope uuid,expected_actor uuid,booking_id uuid,
  expected_version integer,command_key uuid)
returns jsonb language sql volatile security invoker set search_path = '' as $$
  select sc_internal.listing_command('withdraw',expected_scope,expected_actor,booking_id,
    expected_version,null,command_key)
$$;
revoke all on function api.marketplace(uuid,uuid),
  api.publish_listing(uuid,uuid,uuid,integer,integer,uuid),
  api.revise_listing(uuid,uuid,uuid,integer,integer,uuid),
  api.withdraw_listing(uuid,uuid,uuid,integer,uuid) from public, anon, authenticated;
grant execute on function api.marketplace(uuid,uuid),
  api.publish_listing(uuid,uuid,uuid,integer,integer,uuid),
  api.revise_listing(uuid,uuid,uuid,integer,integer,uuid),
  api.withdraw_listing(uuid,uuid,uuid,integer,uuid) to authenticated;
