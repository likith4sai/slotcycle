-- Phase 4D: one proposal, one hold, two indivisible allocations.
-- Existing sale commands retain their contracts. Both modes share booking
-- locks, receipts, allocation exclusivity, history, and participant alerts.
alter table private.listings add column swap_preferences jsonb,
  add constraint swap_no_cash check (swap_preferences is null or total_paise=face_value_paise);
grant update (swap_preferences) on private.listings to slotcycle_reservation;
alter table private.proposals add column counter_id uuid,
  add column counter_version integer,
  add column counter_key uuid generated always as (coalesce(counter_id,target_id)) stored,
  add constraint proposal_swap_legs check (
    (counter_id is null and counter_version is null) or
    (counter_id is not null and counter_id<>target_id and counter_version is not null and counter_version>0 and watch_id is null)),
  add foreign key(scope_id,counter_id,requester_id) references private.listings(scope_id,id,owner_id),
  add unique(scope_id,id,target_id,counter_key);
create unique index proposal_open_swap on private.proposals
 (scope_id,least(target_id,counter_id),greatest(target_id,counter_id))
 where state='pending' and counter_id is not null;
create index proposal_counter on private.proposals(scope_id,counter_id)
 where counter_id is not null and state in ('pending','approved');

alter table private.reservations drop constraint reservation_allocation_required;
alter table private.allocations drop constraint allocations_scope_id_reservation_id_listing_id_fkey,
  drop constraint allocations_scope_id_reservation_id_release_key_key,
  drop constraint allocations_pkey;
alter table private.reservations add column counter_id uuid,
  add column counter_key uuid generated always as (coalesce(counter_id,listing_id)) stored,
  add constraint reservation_distinct_legs check (counter_id is null or counter_id<>listing_id),
  add foreign key(scope_id,proposal_id,listing_id,counter_key)
    references private.proposals(scope_id,id,target_id,counter_key),
  add unique(scope_id,id,listing_id,release_key),
  add unique(scope_id,id,counter_id,release_key);
alter table private.allocations add column leg smallint not null default 1 check (leg in (1,2)),
  add column target_leg uuid generated always as (case when leg=1 then listing_id end) stored,
  add column counter_leg uuid generated always as (case when leg=2 then listing_id end) stored,
  add primary key(scope_id,reservation_id,leg),
  add unique(scope_id,reservation_id,listing_id,release_key),
  add foreign key(scope_id,reservation_id,target_leg,release_key)
    references private.reservations(scope_id,id,listing_id,release_key) deferrable initially deferred,
  add foreign key(scope_id,reservation_id,counter_leg,release_key)
    references private.reservations(scope_id,id,counter_id,release_key) deferrable initially deferred;
alter table private.reservations
  add constraint reservation_allocation_required foreign key(scope_id,id,listing_id,release_key)
    references private.allocations(scope_id,reservation_id,listing_id,release_key) deferrable initially deferred,
  add constraint reservation_counter_required foreign key(scope_id,id,counter_id,release_key)
    references private.allocations(scope_id,reservation_id,listing_id,release_key) deferrable initially deferred;
create index held_counter on private.reservations(scope_id,counter_id) where status='held' and counter_id is not null;

-- Existing fixtures stay stable. Slot seven supplies a reciprocal, same-day,
-- equal-value Last Mile booking at an alternate cinema for the seeker.
alter table private.bookings drop constraint bookings_sample_slot_check,
 add constraint bookings_sample_slot_check check (sample_slot between 2 and 7);
create or replace view private.sample_shows with (security_invoker=true) as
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
 (6,'River Lights','tide','Iris Screens, Gachibowli','Telugu','2D','C',6),
 (7,'Last Mile','road','North Star, Kondapur','Telugu','2D','E',4)
) c(slot,title,style,theatre,language,format,row_name,first_seat)
on c.slot=case when b.id=b.scope_id then 1 else b.sample_slot end;

create function sc_internal.seed_swap_wallet(sid uuid, actor uuid) returns void
language plpgsql volatile security invoker set search_path='' as $$
begin
 -- Anchor to the existing wallet's date, not today's date on a later visit.
 insert into private.bookings(scope_id,owner_id,sample_slot,starts_at,seat_count,face_value_paise,sample_block)
 select sid,actor,7,
   (date_trunc('day',b.starts_at at time zone 'Asia/Kolkata')+interval '17 hours') at time zone 'Asia/Kolkata',
   2,48000,b.sample_block
 from private.bookings b
 where b.scope_id=sid and b.sample_slot=4
   and exists(select from private.actors a where a.scope_id=sid and a.id=actor
     and (a.persona='seeker' or (a.persona='member' and b.owner_id=actor)))
 on conflict do nothing;
end
$$;

create function sc_internal.swap_options(raw jsonb) returns jsonb
language plpgsql immutable security invoker set search_path='' as $$
declare
 f text := raw->>'from'; t text := raw->>'to'; near_time text := raw->>'near';
 cinemas jsonb := raw->'cinemas';
 hhmm constant text := '^([01][0-9]|2[0-3]):[0-5][0-9]$';
begin
 if (jsonb_typeof(raw)='object' and f ~ hhmm and t ~ hhmm and f<=t
 and (near_time='' or (near_time ~ hhmm and near_time between f and t))
 and jsonb_typeof(cinemas)='array'
 and cinemas <@ '["Lake Cinema, Jubilee Hills","North Star, Kondapur","Iris Screens, Gachibowli","City Cinema, Madhapur"]'
 and jsonb_array_length(cinemas)=(select count(distinct value) from jsonb_array_elements_text(cinemas))) is not true
 then return null; end if;
 return jsonb_build_object('from',f,'to',t,'near',near_time,'cinemas',cinemas);
end
$$;

-- One predicate for matching and approval. Pass a fresh decision clock after
-- the locks, never a client clock or a stale transaction-start timestamp.
create function sc_internal.accepts_swap(pref jsonb, theatre text, starts_at timestamptz)
returns boolean language sql stable security invoker set search_path='' as $$
 select pref is not null and (pref->'cinemas'='[]' or pref->'cinemas' ? theatre)
 and to_char(starts_at at time zone 'Asia/Kolkata','HH24:MI') between pref->>'from' and pref->>'to'
$$;

create view private.swap_candidates with (security_invoker=true) as
select a.scope_id,a.id own,a.version+case when ah.expires_at<=statement_timestamp() then 1 else 0 end own_version,
 a.owner_id owner_id,b.id other,b.version+case when bh.expires_at<=statement_timestamp() then 1 else 0 end other_version,
 b.owner_id other_owner,
 coalesce((select pos from jsonb_array_elements_text(a.swap_preferences->'cinemas') with ordinality v(name,pos) where name=y.theatre),5)
 +coalesce((select pos from jsonb_array_elements_text(b.swap_preferences->'cinemas') with ordinality v(name,pos) where name=x.theatre),5) cinema_rank,
 coalesce(abs(extract(epoch from ((y.starts_at at time zone 'Asia/Kolkata')::time-nullif(a.swap_preferences->>'near','')::time))),0)
 +coalesce(abs(extract(epoch from ((x.starts_at at time zone 'Asia/Kolkata')::time-nullif(b.swap_preferences->>'near','')::time))),0) distance,
 least(x.starts_at,y.starts_at)-interval '15 minutes' cutoff,
 jsonb_build_object('id',b.id,'version',b.version+case when bh.expires_at<=statement_timestamp() then 1 else 0 end,
 'status','active','title',y.title,'style',y.style,'theatre',y.theatre,'language',y.language,'format',y.format,
 'seats',y.seats,'startsAt',floor(extract(epoch from y.starts_at)*1000)::bigint,'totalPaise',y.face_value_paise) item
from private.listings a join private.listings b on b.scope_id=a.scope_id and b.owner_id<>a.owner_id
join private.sample_shows x on x.scope_id=a.scope_id and x.id=a.booking_id
join private.sample_shows y on y.scope_id=b.scope_id and y.id=b.booking_id
join private.eligible_actors ea on ea.scope_id=a.scope_id and ea.id=a.owner_id
join private.eligible_actors eb on eb.scope_id=b.scope_id and eb.id=b.owner_id
left join private.reservations ah on ah.scope_id=a.scope_id and a.id in (ah.listing_id,ah.counter_id) and ah.status='held'
left join private.reservations bh on bh.scope_id=b.scope_id and b.id in (bh.listing_id,bh.counter_id) and bh.status='held'
where a.swap_preferences is not null and b.swap_preferences is not null
 and (a.state='active' or (a.state='held' and ah.expires_at<=statement_timestamp()))
 and (b.state='active' or (b.state='held' and bh.expires_at<=statement_timestamp()))
 and least(x.starts_at,y.starts_at)>statement_timestamp()+interval '15 minutes'
 and x.title=y.title and x.language=y.language and x.format=y.format
 and (x.starts_at at time zone 'Asia/Kolkata')::date=(y.starts_at at time zone 'Asia/Kolkata')::date
 and (x.starts_at<>y.starts_at or x.theatre<>y.theatre)
 and x.seat_count=y.seat_count and x.face_value_paise=y.face_value_paise
 and cardinality(x.seats)=x.seat_count and cardinality(y.seats)=y.seat_count
 and sc_internal.accepts_swap(a.swap_preferences,y.theatre,y.starts_at)
 and sc_internal.accepts_swap(b.swap_preferences,x.theatre,x.starts_at);

-- The view's statement-time test is useful for display, but approval additionally
-- checks the live cutoff after waits and never relies on an expired projection.
create function sc_internal.swap_eligible(sid uuid, a uuid, b uuid, decision timestamptz) returns boolean
language sql volatile security invoker set search_path='' as $$
 select exists(select from private.swap_candidates c
   join private.listings x on x.scope_id=c.scope_id and x.id=c.own and x.state='active'
   join private.listings y on y.scope_id=c.scope_id and y.id=c.other and y.state='active'
   where c.scope_id=sid and c.own=a and c.other=b and c.cutoff>decision)
$$;

-- Close conflicting pending rows in one update, including the counter leg.
create or replace function sc_internal.close_pending(sid uuid,lid uuid,reason_code text,at_time timestamptz)
returns void language sql volatile security invoker set search_path='' as $$
 with closed as (
  update private.proposals set state='closed',reason=reason_code,version=version+1
   where scope_id=sid and (target_id=lid or counter_id=lid) and state='pending'
   returning scope_id,id,version,requester_id,recipient_id,counter_id
 ), logged as (
  insert into private.events(scope_id,proposal_id,proposal_version,action,occurred_at)
   select scope_id,id,version,reason_code,at_time from closed returning scope_id,id,proposal_id
 )
 insert into private.alerts(scope_id,event_id,recipient_id)
 select e.scope_id,e.id,c.requester_id from logged e join closed c on c.scope_id=e.scope_id and c.id=e.proposal_id
 union all
 select e.scope_id,e.id,c.recipient_id from logged e join closed c on c.scope_id=e.scope_id and c.id=e.proposal_id
 where c.counter_id is not null
$$;

create or replace function sc_internal.finish_hold(h private.reservations,outcome text,decision timestamptz,cutoff timestamptz)
returns jsonb language plpgsql volatile security invoker set search_path='' as $$
declare p private.proposals; listing_version integer; affected integer;
begin
 update private.reservations set status=outcome,ended_at=decision,version=version+1
 where scope_id=h.scope_id and id=h.id and status='held' returning * into strict h;
 if outcome<>'completed' then
  update private.allocations set released_at=decision
   where scope_id=h.scope_id and reservation_id=h.id and released_at is null;
  get diagnostics affected=row_count;
  if affected<>(case when h.counter_id is null then 1 else 2 end) then raise exception 'Incomplete allocation release'; end if;
 end if;
 update private.listings l set version=l.version+1,state=case when outcome='completed' then 'completed'
   when decision<b.starts_at-interval '15 minutes' then 'active' else 'expired' end
 from private.bookings b where b.scope_id=l.scope_id and b.id=l.booking_id
 and l.scope_id=h.scope_id and l.id in (h.listing_id,h.counter_id) and l.state='held';
 get diagnostics affected=row_count;
 if affected<>(case when h.counter_id is null then 1 else 2 end) then raise exception 'Incomplete listing release'; end if;
 select version into strict listing_version from private.listings where scope_id=h.scope_id and id=h.listing_id;
 update private.proposals set version=version+1,state=case when outcome='completed' then 'completed' else 'closed' end,
 reason=nullif(outcome,'completed') where scope_id=h.scope_id and id=h.proposal_id and state='approved' returning * into strict p;
 perform sc_internal.record_transition(p,outcome,decision);
 return jsonb_build_object('ok',outcome<>'expired','reservation_id',h.id,'status',outcome,
 'version',h.version,'listing_version',listing_version,'ended_at',decision)
 ||case when outcome='expired' then '{"code":"HOLD_EXPIRED"}'::jsonb else '{}'::jsonb end;
end
$$;

-- Lock an entire known booking set before locking proposals/holds. Include
-- any existing attached hold. Recheck expansion after waiting, and return
-- stale without taking a lower lock if a concurrent approval enlarged it.
create function sc_internal.lock_swap(sid uuid, bids uuid[]) returns boolean
language plpgsql volatile security invoker set search_path='' as $$
declare locked uuid[]; lids uuid[];
begin
 select array_agg(distinct bid order by bid) into locked from (
  select unnest(bids) bid union all
  select link.booking_id from private.listings l join private.reservations h
  on h.scope_id=l.scope_id and l.id in (h.listing_id,h.counter_id) and h.status='held'
  join private.listings link on link.scope_id=h.scope_id and link.id in (h.listing_id,h.counter_id)
  where l.scope_id=sid and l.booking_id=any(bids)
 ) q;
 perform id from private.bookings where scope_id=sid and id=any(locked) order by id for update;
 if exists(select from private.listings l join private.reservations h
 on h.scope_id=l.scope_id and l.id in (h.listing_id,h.counter_id) and h.status='held'
 join private.listings link on link.scope_id=h.scope_id and link.id in (h.listing_id,h.counter_id)
 where l.scope_id=sid and l.booking_id=any(locked) and not link.booking_id=any(locked)) then return false; end if;
 select array_agg(id) into lids from private.listings where scope_id=sid and booking_id=any(locked);
 perform id from private.listings where scope_id=sid and id=any(lids) order by id for update;
 perform id from private.proposals where scope_id=sid and (target_id=any(lids) or counter_id=any(lids))
 and state in ('pending','approved') order by id for update;
 perform id from private.reservations where scope_id=sid and (listing_id=any(lids) or counter_id=any(lids))
 and status='held' order by id for update;
 return true;
end
$$;

alter table private.proposals drop constraint proposals_reason_check,
 add constraint proposals_reason_check check (reason in ('conflict','expired','cancelled','changed','withdrawn','declined'));
alter table private.events drop constraint events_action_check,
 add constraint events_action_check check (action in ('requested','approved','conflict','completed','cancelled','expired','changed','withdrawn','declined'));

create function sc_internal.apply_swap(sid uuid,actor uuid,op text,args jsonb) returns jsonb
language plpgsql volatile security invoker set search_path='' as $$
declare
 unavailable constant jsonb := '{"ok":false,"code":"NO_LONGER_AVAILABLE"}';
 stale constant jsonb := '{"ok":false,"code":"STALE_VERSION"}';
 invalid constant jsonb := '{"ok":false,"code":"INVALID_SWAP"}';
 bid uuid := (args->>'booking')::uuid;
 own_id uuid := (args->>'own')::uuid;
 other_id uuid := (args->>'other')::uuid;
 target uuid := (args->>'id')::uuid;
 expected integer := (args->>'version')::int;
 own_version integer := (args->>'ownVersion')::int;
 other_version integer := (args->>'otherVersion')::int;
 l private.listings; c private.listings; p private.proposals; h private.reservations; due private.reservations;
 b private.bookings; bids uuid[]; opts jsonb; decision timestamptz; deadline timestamptz; result jsonb;
begin
 if op in ('publish','revise','withdraw') then
  select * into b from private.bookings where scope_id=sid and id=bid and owner_id=actor
    and (sample_slot is not null or id=sid);
  if not found then return unavailable; end if;
  bids:=array[bid];
 elsif op='propose' then
  select * into l from private.listings where scope_id=sid and id=other_id and owner_id<>actor;
  select * into c from private.listings where scope_id=sid and id=own_id and owner_id=actor;
  if l.id is null or c.id is null or l.id=c.id then return unavailable; end if;
  bids:=array[l.booking_id,c.booking_id];
 elsif op in ('approve','decline','retract') then
  select * into p from private.proposals where scope_id=sid and id=target and counter_id is not null
   and (case when op='retract' then requester_id=actor else recipient_id=actor end);
  if not found then return unavailable; end if;
  select array_agg(booking_id) into bids from private.listings where scope_id=sid and id in (p.target_id,p.counter_id);
 elsif op in ('confirm','cancel') then
  select r.* into h from private.reservations r join private.proposals q on q.scope_id=r.scope_id and q.id=r.proposal_id
   where r.scope_id=sid and r.id=target and r.counter_id is not null
   and (q.requester_id=actor or (op='cancel' and q.recipient_id=actor));
  if not found then return unavailable; end if;
  select array_agg(booking_id) into bids from private.listings where scope_id=sid and id in (h.listing_id,h.counter_id);
 else return invalid;
 end if;
 if not sc_internal.lock_swap(sid,bids) then return stale; end if;
 perform sc_internal.assert_actor(sid,actor);
 decision:=clock_timestamp();

 -- Expire all attached swap holds before checking projected versions. The
 -- canonical lock set contains both legs; no one-leg cleanup is possible.
 for due in select r.* from private.reservations r where r.scope_id=sid and r.status='held'
   and r.counter_id is not null and r.expires_at<=decision and exists
   (select from private.listings z where z.scope_id=sid and z.id in (r.listing_id,r.counter_id) and z.booking_id=any(bids))
   order by r.id
 loop
   result:=sc_internal.finish_hold(due,'expired',decision,due.expires_at);
   if op in ('confirm','cancel') and target=due.id then return result; end if;
 end loop;

 if op in ('publish','revise','withdraw') then
  select * into l from private.listings where scope_id=sid and booking_id=bid;
  if expected is distinct from coalesce(l.version,0) then return stale; end if;
  if decision>=b.starts_at-interval '15 minutes' then return unavailable; end if;
  if op<>'withdraw' then
   opts:=sc_internal.swap_options(args->'criteria');
   if opts is null then return invalid; end if;
  end if;
  if op='publish' then
   if l.id is null then
    insert into private.listings(scope_id,booking_id,owner_id,face_value_paise,total_paise,swap_preferences)
    values(sid,bid,actor,b.face_value_paise,b.face_value_paise,opts) returning * into l;
   elsif l.state='withdrawn' then
    update private.listings set state='active',version=version+1,total_paise=b.face_value_paise,swap_preferences=opts
    where scope_id=sid and id=l.id returning * into l;
   else return unavailable; end if;
  elsif l.state is distinct from 'active' or l.swap_preferences is null then return unavailable;
  elsif op='withdraw' or opts is distinct from l.swap_preferences then
   perform sc_internal.close_pending(sid,l.id,case when op='withdraw' then 'withdrawn' else 'changed' end,decision);
   update private.listings set state=case when op='withdraw' then 'withdrawn' else 'active' end,
    swap_preferences=coalesce(opts,swap_preferences),version=version+1 where scope_id=sid and id=l.id returning * into l;
  end if;
  return jsonb_build_object('ok',true,'listing_id',l.id,'status',l.state,'version',l.version);
 end if;

 if op in ('confirm','cancel') then
  select * into strict h from private.reservations where scope_id=sid and id=target;
  if h.status='expired' then return '{"ok":false,"code":"HOLD_EXPIRED"}'; end if;
  if h.status<>'held' then return unavailable; end if;
  if expected is distinct from h.version then return stale; end if;
  select * into strict p from private.proposals where scope_id=sid and id=h.proposal_id;
  if op='confirm' and not exists(select from private.eligible_actors where scope_id=sid and id=p.recipient_id) then return unavailable; end if;
  decision:=clock_timestamp();
  return sc_internal.finish_hold(h,case when decision>=h.expires_at then 'expired'
   when op='confirm' then 'completed' else 'cancelled' end,decision,h.expires_at);
 end if;

 if op<>'propose' then
  select * into strict p from private.proposals where scope_id=sid and id=target;
  if p.state<>'pending' then return unavailable; end if;
  if expected is distinct from p.version then return stale; end if;
  own_id:=p.counter_id; other_id:=p.target_id;
  if op in ('decline','retract') then
   update private.proposals set state='closed',reason=case when op='decline' then 'declined' else 'withdrawn' end,version=version+1
   where scope_id=sid and id=p.id returning * into p;
   perform sc_internal.record_transition(p,p.reason,decision);
   return jsonb_build_object('ok',true,'status',p.reason,'proposal_id',p.id,'version',p.version);
  end if;
 end if;
 select * into strict l from private.listings where scope_id=sid and id=other_id;
 select * into strict c from private.listings where scope_id=sid and id=own_id;
 decision:=clock_timestamp();
 if not sc_internal.swap_eligible(sid,c.id,l.id,decision) then return unavailable; end if;
 if op='propose' then
  if own_version is distinct from c.version or other_version is distinct from l.version then return stale; end if;
  select * into p from private.proposals where scope_id=sid and state='pending'
   and least(target_id,counter_id)=least(l.id,c.id) and greatest(target_id,counter_id)=greatest(l.id,c.id)
   and counter_id is not null;
  if not found then
   if exists(select from private.proposals where scope_id=sid and target_id=l.id and requester_id=actor and state='pending') then return unavailable; end if;
   insert into private.proposals(scope_id,target_id,recipient_id,requester_id,listing_version,quoted_paise,counter_id,counter_version)
   values(sid,l.id,l.owner_id,actor,l.version,l.face_value_paise,c.id,c.version) returning * into p;
   perform sc_internal.record_transition(p,'requested',decision);
  end if;
  return jsonb_build_object('ok',true,'proposal_id',p.id,'status','pending','version',p.version);
 end if;
 if p.listing_version<>l.version or p.counter_version<>c.version then return stale; end if;
 select min(starts_at)-interval '15 minutes' into deadline from private.bookings where scope_id=sid and id=any(bids);
 decision:=clock_timestamp();
 if decision>=deadline then return unavailable; end if;
 insert into private.reservations(scope_id,proposal_id,listing_id,counter_id,approved_at,expires_at)
 values(sid,p.id,l.id,c.id,decision,least(decision+interval '5 minutes',deadline)) returning * into h;
 insert into private.allocations(scope_id,reservation_id,listing_id,booking_id,leg)
 values(sid,h.id,l.id,l.booking_id,1),(sid,h.id,c.id,c.booking_id,2);
 update private.listings set state='held',version=version+1 where scope_id=sid and id in (l.id,c.id);
 update private.proposals set state='approved',version=version+1 where scope_id=sid and id=p.id returning * into p;
 perform sc_internal.record_transition(p,'approved',decision);
 perform sc_internal.close_pending(sid,l.id,'conflict',decision);
 perform sc_internal.close_pending(sid,c.id,'conflict',decision);
 return jsonb_build_object('ok',true,'reservation_id',h.id,'status','held','version',h.version,'expires_at',h.expires_at,'server_time',decision);
end
$$;

-- Scoped definer is the only client-callable mutation entry. Keep the same
-- replay semantics as offers and watches, including cross-operation keys.
create function sc_internal.swap_command(sid uuid,actor uuid,op text,args jsonb,token uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare payload jsonb:=jsonb_build_array('swap',op,args); receipt private.receipts; result jsonb;
begin
 perform sc_internal.assert_actor(sid,actor);
 if op is null or op not in ('publish','revise','withdraw','propose','approve','decline','retract','confirm','cancel')
 or token is null or jsonb_typeof(args) is distinct from 'object' or length(args::text)>1400 then
  return '{"ok":false,"code":"INVALID_SWAP"}'; end if;
 insert into private.receipts(scope_id,actor_id,command_key,intent) values(sid,actor,token,payload) on conflict do nothing;
 if not found then
  perform sc_internal.assert_actor(sid,actor);
  select * into strict receipt from private.receipts where scope_id=sid and actor_id=actor and command_key=token;
  if receipt.intent<>payload then return '{"ok":false,"code":"KEY_REUSED"}'; end if;
  return receipt.response;
 end if;
 begin
  result:=sc_internal.apply_swap(sid,actor,op,args);
 exception when data_exception then result:='{"ok":false,"code":"INVALID_SWAP"}'; end;
 update private.receipts set response=result where scope_id=sid and actor_id=actor and command_key=token;
 if not found or result is null then raise exception 'Command receipt unavailable'; end if;
 return result;
end
$$;
grant create on schema sc_internal to slotcycle_reservation;
alter function sc_internal.swap_command(uuid,uuid,text,jsonb,uuid) owner to slotcycle_reservation;
revoke create on schema sc_internal from slotcycle_reservation;
revoke all on private.swap_candidates from public,anon,authenticated;
grant select on private.swap_candidates to slotcycle_reservation;
revoke all on function sc_internal.seed_swap_wallet(uuid,uuid),sc_internal.swap_options(jsonb),
 sc_internal.accepts_swap(jsonb,text,timestamptz),sc_internal.swap_eligible(uuid,uuid,uuid,timestamptz),
 sc_internal.lock_swap(uuid,uuid[]),sc_internal.apply_swap(uuid,uuid,text,jsonb),
 sc_internal.swap_command(uuid,uuid,text,jsonb,uuid) from public,anon,authenticated;
grant execute on function sc_internal.seed_swap_wallet(uuid,uuid),sc_internal.swap_options(jsonb),
 sc_internal.accepts_swap(jsonb,text,timestamptz),sc_internal.swap_eligible(uuid,uuid,uuid,timestamptz),
 sc_internal.lock_swap(uuid,uuid[]),sc_internal.apply_swap(uuid,uuid,text,jsonb) to slotcycle_reservation;
grant execute on function sc_internal.swap_command(uuid,uuid,text,jsonb,uuid) to authenticated;
create function api.swap_command(expected_scope uuid,expected_actor uuid,operation text,args jsonb,command_key uuid)
returns jsonb language sql volatile security invoker set search_path='' as $$
 select sc_internal.swap_command(expected_scope,expected_actor,operation,args,command_key)
$$;
revoke all on function api.swap_command(uuid,uuid,text,jsonb,uuid) from public,anon,authenticated;
grant execute on function api.swap_command(uuid,uuid,text,jsonb,uuid) to authenticated;

-- Existing sale endpoints cannot act on a swap leg, even against a forged RPC.
create or replace function sc_internal.apply_offer(op text, sid uuid, actor uuid, target uuid, expected integer)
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
  if l.swap_preferences is not null then return unavailable; end if;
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
create or replace function sc_internal.apply_listing(op text, sid uuid, actor uuid, bid uuid,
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
  if l.swap_preferences is not null and l.state<>'withdrawn' then return unavailable; end if;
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
      update private.listings set state='active',version=version+1,total_paise=amount,swap_preferences=null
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
create or replace view private.watch_pairs with (security_invoker=true) as
select w.scope_id,w.id wid,w.version wver,w.actor_id subscriber,w.muted,
 l.id lid,l.version+case when h.expires_at<=ts then 1 else 0 end lver,l.owner_id holder,
 (select pos from jsonb_array_elements_text(c->'cinemas') with ordinality t(name,pos)
    where name=b.theatre) cinema_rank,
 case when c->>'prefer'=b.format then 0 else 1 end format_rank,
 abs(extract(epoch from (local_start::time-nullif(c->>'near','')::time))) distance,
 l.total_paise,l.published_at
from private.watches w
join private.listings l on l.scope_id=w.scope_id and l.owner_id<>w.actor_id
join private.sample_shows b on b.scope_id=l.scope_id and b.id=l.booking_id
join private.eligible_actors buyer on buyer.scope_id=w.scope_id and buyer.id=w.actor_id
join private.eligible_actors seller on seller.scope_id=l.scope_id and seller.id=l.owner_id
left join private.reservations h on h.scope_id=l.scope_id and h.listing_id=l.id and h.status='held'
cross join lateral (select w.criteria c,b.starts_at at time zone 'Asia/Kolkata' local_start,
  statement_timestamp() ts) v
where l.swap_preferences is null and w.closed_at is null and w.ends_at>ts and b.starts_at>ts+interval '15 minutes'
 and (l.state='active' or (l.state='held' and h.expires_at<=ts))
 and b.title=c->>'movie' and b.seat_count=(c->>'count')::int and cardinality(b.seats)=b.seat_count
 and local_start::date=(c->>'day')::date and to_char(local_start,'HH24:MI') between c->>'from' and c->>'to'
 and (c->>'max' is null or l.total_paise<=(c->>'max')::int)
 and (c->'cinemas'='[]' or c->'cinemas' ? b.theatre)
 and (c->'formats'='[]' or c->'formats' ? b.format)
 and (c->'languages'='[]' or c->'languages' ? b.language);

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
    left join private.reservations h on h.scope_id=l.scope_id and l.id in (h.listing_id,h.counter_id) and h.status='held'
    where b.scope_id=sid
  ), items as (
    select *,details || jsonb_build_object('id',lid,'status',status,'version',revision,'swapPreferences',swap_preferences,
      'totalPaise',coalesce(total_paise,face_value_paise)) item from inventory
  ), activity as (
    select i.details || jsonb_build_object('id',p.id,'totalPaise',p.quoted_paise,
      'owner',p.recipient_id=actor,'listing',p.target_id,'reservation',r.id,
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

-- Match inbox entries are scoped to the owner and the exact two versions.
-- Refresh computes new matches, including concurrently published pairs.
create table private.swap_match_alerts (
 scope_id uuid not null references private.scopes on delete cascade,
 id uuid not null default gen_random_uuid(),
 recipient_id uuid not null,
 own uuid not null,
 other uuid not null,
 own_version integer not null,
 other_version integer not null,
 created_at timestamptz not null default clock_timestamp(),
 read_at timestamptz,
 primary key(scope_id,id),
 unique(scope_id,own,own_version,other,other_version),
 foreign key(scope_id,own,recipient_id) references private.listings(scope_id,id,owner_id),
 foreign key(scope_id,other) references private.listings(scope_id,id),
 check (own<>other)
);
alter table private.swap_match_alerts enable row level security;
alter table private.swap_match_alerts force row level security;
create policy swap_alert_scope on private.swap_match_alerts to slotcycle_reservation
 using (scope_id=(select sc_internal.reservation_scope()));
revoke all on private.swap_match_alerts from public,anon,authenticated;
grant select,insert on private.swap_match_alerts to slotcycle_reservation;
grant update(read_at) on private.swap_match_alerts to slotcycle_reservation;
create index swap_alert_recipient on private.swap_match_alerts(scope_id,recipient_id,created_at desc);

alter function sc_internal.marketplace(uuid,uuid) rename to marketplace_watches;
revoke execute on function sc_internal.marketplace_watches(uuid,uuid) from authenticated;
create function sc_internal.marketplace(sid uuid,actor uuid) returns jsonb
language plpgsql volatile security definer set search_path='' as $$
declare base jsonb; extra jsonb; notices jsonb;
begin
 perform sc_internal.assert_actor(sid,actor);
 base:=sc_internal.marketplace_watches(sid,actor);
 insert into private.swap_match_alerts(scope_id,recipient_id,own,other,own_version,other_version)
 select sid,actor,own,other,own_version,other_version from private.swap_candidates
 where scope_id=sid and owner_id=actor order by own,other on conflict do nothing;
 with pairs as materialized (
  select * from private.swap_candidates where scope_id=sid and owner_id=actor
 )
 select coalesce((select jsonb_agg(jsonb_build_object('own',own,'ownVersion',own_version,'other',item)
      order by own,cinema_rank,distance,other) from pairs),'[]'),
   coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'action','swap_match','watch',null,
      'listing',a.other,'swapOwn',a.own,'proposal',null,'read',a.read_at is not null,'at',a.created_at)
      order by (a.read_at is null) desc,a.created_at desc,a.id)
      from private.swap_match_alerts a join pairs p on p.own=a.own and p.other=a.other
      and p.own_version=a.own_version and p.other_version=a.other_version
      where a.scope_id=sid and a.recipient_id=actor),'[]') into extra,notices;
 return base||jsonb_build_object('swapMatches',extra,'alerts',notices||(base->'alerts'));
end
$$;
grant create on schema sc_internal to slotcycle_reservation;
alter function sc_internal.marketplace(uuid,uuid) owner to slotcycle_reservation;
revoke create on schema sc_internal from slotcycle_reservation;
revoke all on function sc_internal.marketplace(uuid,uuid) from public,anon,authenticated;
grant execute on function sc_internal.marketplace(uuid,uuid) to authenticated;
create or replace function api.marketplace(expected_scope uuid,expected_actor uuid)
returns jsonb language sql volatile security invoker set search_path='' as $$
 select sc_internal.marketplace(expected_scope,expected_actor)
$$;

create or replace function sc_internal.change_watch(sid uuid,actor uuid,op text,args jsonb) returns jsonb
language plpgsql volatile security invoker set search_path='' as $$
declare
 target uuid := (args->>'id')::uuid;
 listing uuid := (args->>'listing')::uuid;
 lv int := (args->>'listingVersion')::int;
 w private.watches;
 options_in jsonb;
 deadline timestamptz;
 result jsonb;
 stale constant jsonb := '{"ok":false,"code":"STALE_VERSION"}';
 invalid constant jsonb := '{"ok":false,"code":"INVALID_WATCH"}';
begin
 if op='read' and target is not null then
   update private.swap_match_alerts set read_at=clock_timestamp() where scope_id=sid and recipient_id=actor and id=target and read_at is null;
   update private.alerts set read_at=clock_timestamp()
     where scope_id=sid and recipient_id=actor and event_id=target and read_at is null;
   update private.match_alerts set read_at=clock_timestamp()
     where scope_id=sid and recipient_id=actor and id=target and read_at is null;
   return '{"ok":true}';
 end if;
 if op='request' then
   -- The booking lock precedes any linked watch lock, including on completion.
   perform b.id from private.bookings b join private.listings l
    on l.scope_id=b.scope_id and l.booking_id=b.id where b.scope_id=sid and l.id=listing for update of b;
   if not found then return stale; end if;
 end if;
 if target is not null then
   select * into w from private.watches where scope_id=sid and actor_id=actor and id=target
     and closed_at is null for update;
   if not found or w.version is distinct from (args->>'version')::int then return stale; end if;
 elsif op<>'save' then return invalid;
 end if;
 if op='save' then
   options_in := sc_internal.options(args->'criteria');
   if options_in is null then return invalid; end if;
   deadline := (((options_in->>'day')::date+(options_in->>'to')::time)
     at time zone 'Asia/Kolkata')-interval '15 minutes';
   if deadline<=clock_timestamp() then return invalid; end if;
   if target is null then
     insert into private.watches(scope_id,actor_id,criteria,ends_at,muted)
       values(sid,actor,options_in,deadline,coalesce((args->>'muted')::boolean,false))
       on conflict do nothing returning * into w;
     if not found then return '{"ok":false,"code":"DUPLICATE_WATCH"}'; end if;
   else
     begin
       update private.watches set criteria=options_in,ends_at=deadline,
         muted=coalesce((args->>'muted')::boolean,w.muted),
         version=version+case when criteria<>options_in then 1 else 0 end
         where scope_id=sid and id=target returning * into strict w;
     exception when unique_violation then return '{"ok":false,"code":"DUPLICATE_WATCH"}'; end;
   end if;
   perform sc_internal.notify_matches(sid,actor,null);
   return jsonb_build_object('ok',true,'id',w.id,'version',w.version);
 elsif op='close' then
   update private.watches set closed_at=clock_timestamp() where scope_id=sid and id=target;
   return '{"ok":true}';
 elsif op='request' then
   if not exists (select from private.watch_pairs where scope_id=sid and wid=w.id and wver=w.version
      and lid=listing and lver=lv and subscriber=actor) then return stale; end if;
   result := sc_internal.apply_offer('request',sid,actor,listing,lv);
   if result->>'status'='pending' then
     update private.proposals set watch_id=w.id,watch_version=w.version
       where scope_id=sid and requester_id=actor and id=(result->>'proposal_id')::uuid and watch_id is null;
   end if;
   return result;
 end if;
 return invalid;
end
$$;
