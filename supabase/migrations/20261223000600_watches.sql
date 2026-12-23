-- Only a scoped worker may access watch preferences and notification records.
create table private.watches (
 scope_id uuid not null references private.scopes on delete cascade,
 id uuid not null default gen_random_uuid(),
 actor_id uuid not null,
 criteria jsonb not null,
 version integer not null default 1,
 muted boolean not null default false,
 ends_at timestamptz not null,
 closed_at timestamptz,
 created_at timestamptz not null default clock_timestamp(),
 primary key(scope_id,id),
 unique(scope_id,id,actor_id),
 foreign key(scope_id,actor_id) references private.actors(scope_id,id)
);
create unique index watch_once on private.watches(scope_id,actor_id,criteria) where closed_at is null;
alter table private.proposals add watch_id uuid, add watch_version integer,
 add foreign key(scope_id,watch_id,requester_id) references private.watches(scope_id,id,actor_id);
alter table private.listings add published_at timestamptz not null default clock_timestamp();
alter table private.alerts add read_at timestamptz;
create table private.match_alerts (
 scope_id uuid not null references private.scopes on delete cascade,
 id uuid not null default gen_random_uuid(),
 recipient_id uuid not null,
 watch_id uuid not null,
 wver integer not null,
 listing_id uuid not null,
 lver integer not null,
 created_at timestamptz not null default clock_timestamp(),
 read_at timestamptz,
 primary key(scope_id,id),
 unique(scope_id,watch_id,wver,listing_id,lver),
 foreign key(scope_id,watch_id,recipient_id) references private.watches(scope_id,id,actor_id),
 foreign key(scope_id,listing_id) references private.listings(scope_id,id)
);
create index match_inbox on private.match_alerts(scope_id,recipient_id,created_at desc);
revoke all on private.watches,private.match_alerts from public,anon,authenticated;
alter table private.watches enable row level security;
alter table private.watches force row level security;
alter table private.match_alerts enable row level security;
alter table private.match_alerts force row level security;
create policy watch_scope on private.watches to slotcycle_reservation
 using (scope_id=(select sc_internal.reservation_scope()));
create policy match_scope on private.match_alerts to slotcycle_reservation
 using (scope_id=(select sc_internal.reservation_scope()));
grant select,insert on private.watches,private.match_alerts to slotcycle_reservation;
grant update(criteria,version,muted,ends_at,closed_at) on private.watches to slotcycle_reservation;
grant update(read_at) on private.match_alerts,private.alerts to slotcycle_reservation;
grant update(watch_id,watch_version) on private.proposals to slotcycle_reservation;

-- The synthetic catalog uses one contiguous block per indivisible booking.
-- One predicate for both directions, ordered by preferences in the projection.
create view private.watch_pairs with (security_invoker=true) as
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
where w.closed_at is null and w.ends_at>ts and b.starts_at>ts+interval '15 minutes'
 and (l.state='active' or (l.state='held' and h.expires_at<=ts))
 and b.title=c->>'movie' and b.seat_count=(c->>'count')::int and cardinality(b.seats)=b.seat_count
 and local_start::date=(c->>'day')::date and to_char(local_start,'HH24:MI') between c->>'from' and c->>'to'
 and (c->>'max' is null or l.total_paise<=(c->>'max')::int)
 and (c->'cinemas'='[]' or c->'cinemas' ? b.theatre)
 and (c->'formats'='[]' or c->'formats' ? b.format)
 and (c->'languages'='[]' or c->'languages' ? b.language);
revoke all on private.watch_pairs from public,anon,authenticated;
grant select on private.watch_pairs to slotcycle_reservation;

create function sc_internal.notify_matches(sid uuid,actor uuid,lst uuid) returns void
language sql volatile security invoker set search_path='' as $$
 insert into private.match_alerts(scope_id,recipient_id,watch_id,wver,listing_id,lver)
 select sid,subscriber,wid,wver,lid,lver from private.watch_pairs
 where scope_id=sid and not muted and (actor is null or subscriber=actor) and (lst is null or lid=lst)
 order by wid,lid on conflict do nothing
$$;
create function sc_internal.watch_transition() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
 if tg_table_name='listings' then
   if exists(select from private.watches where scope_id=new.scope_id and closed_at is null)
     then perform sc_internal.notify_matches(new.scope_id,null,new.id); end if;
 else
   update private.watches set closed_at=clock_timestamp() where scope_id=new.scope_id
     and actor_id=new.requester_id and id=new.watch_id and version=new.watch_version and closed_at is null;
 end if;
 return new;
end
$$;
create trigger suggest_offer after insert or update of version on private.listings
 for each row when (new.state='active') execute function sc_internal.watch_transition();
create trigger finish_watch after update of state on private.proposals
 for each row when (new.state='completed' and new.watch_id is not null) execute function sc_internal.watch_transition();

create function sc_internal.options(raw jsonb) returns jsonb
language plpgsql immutable security invoker set search_path='' as $$
declare
 f text := raw->>'from'; t text := raw->>'to'; near_time text := raw->>'near';
 fmt text := raw->>'prefer'; cinemas jsonb := raw->'cinemas';
 langs jsonb := raw->'languages'; formats jsonb := raw->'formats';
 hhmm text := '^([01][0-9]|2[0-3]):[0-5][0-9]$';
begin
 if (raw->>'movie' in ('River Lights','Solar Drift','Wild Bloom','Last Mile')
   and raw->>'day' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' and raw->>'count' ~ '^[1-3]$'
   and (raw->>'max' is null or (raw->>'max')::int>0)
   and f ~ hhmm and t ~ hhmm and f<=t and (near_time='' or near_time ~ hhmm and near_time between f and t)
   and jsonb_typeof(cinemas)='array' and jsonb_typeof(langs)='array' and jsonb_typeof(formats)='array'
   and cinemas <@ '["Lake Cinema, Jubilee Hills","North Star, Kondapur","Iris Screens, Gachibowli","City Cinema, Madhapur"]'
   and langs <@ '["English","Telugu","Hindi"]' and formats <@ '["2D","3D"]'
   and fmt in ('','2D','3D') and (fmt='' or formats='[]' or formats ? fmt)
   and jsonb_array_length(cinemas)=(select count(distinct value) from jsonb_array_elements_text(cinemas))
 ) is not true then return null; end if;
 return jsonb_build_object('movie',raw->>'movie','day',raw->>'day','count',(raw->>'count')::int,
  'from',f,'to',t,'near',near_time,'prefer',fmt,'max',(raw->>'max')::int,'cinemas',cinemas,
  'languages',coalesce((select jsonb_agg(distinct value order by value) from jsonb_array_elements_text(langs)),'[]'),
  'formats',coalesce((select jsonb_agg(distinct value order by value) from jsonb_array_elements_text(formats)),'[]'));
end
$$;

create function sc_internal.change_watch(sid uuid,actor uuid,op text,args jsonb) returns jsonb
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

create function sc_internal.watch_command(sid uuid,actor uuid,op text,args jsonb,token uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare
 payload jsonb := jsonb_build_array('watch',op,args);
 receipt private.receipts;
 result jsonb;
begin
 perform sc_internal.assert_actor(sid,actor);
 if op is null or op not in ('save','close','request','read') or token is null
   or jsonb_typeof(args) is distinct from 'object' or length(args::text)>1400
   then return '{"ok":false,"code":"INVALID_WATCH"}'; end if;
 insert into private.receipts(scope_id,actor_id,command_key,intent) values(sid,actor,token,payload)
   on conflict (scope_id,actor_id,command_key) do nothing;
 if not found then
   perform sc_internal.assert_actor(sid,actor);
   select * into strict receipt from private.receipts where scope_id=sid and actor_id=actor and command_key=token;
   if receipt.intent<>payload then return '{"ok":false,"code":"KEY_REUSED"}'; end if;
   return receipt.response;
 end if;
 begin
   result := sc_internal.change_watch(sid,actor,op,args);
 exception when data_exception then result := '{"ok":false,"code":"INVALID_WATCH"}'; end;
 update private.receipts set response=result where scope_id=sid and actor_id=actor and command_key=token;
 if not found or result is null then raise exception 'Command receipt unavailable'; end if;
 return result;
end
$$;

-- Refresh also reconciles overlapping watch and publication transactions.
alter function sc_internal.marketplace(uuid,uuid) rename to inventory_snapshot;
revoke execute on function sc_internal.inventory_snapshot(uuid,uuid) from authenticated;
create function sc_internal.marketplace(sid uuid,actor uuid) returns jsonb
language plpgsql volatile security definer set search_path='' as $$
declare
 base jsonb := sc_internal.inventory_snapshot(sid,actor);
 extra jsonb;
begin
 perform sc_internal.notify_matches(sid,actor,null);
 with pairs as materialized (select * from private.watch_pairs where scope_id=sid),
 inbox as (
   select m.id,'match' action,m.created_at,m.read_at,m.listing_id lid,m.watch_id wid,null::uuid pid
   from private.match_alerts m join pairs p on p.wid=m.watch_id and p.wver=m.wver
    and p.lid=m.listing_id and p.lver=m.lver and not p.muted
   where m.scope_id=sid and m.recipient_id=actor
   union all
   select a.event_id,e.action,e.occurred_at,a.read_at,q.target_id,null,q.id
   from private.alerts a join private.events e on e.scope_id=a.scope_id and e.id=a.event_id
   join private.proposals q on q.scope_id=e.scope_id and q.id=e.proposal_id
   where a.scope_id=sid and a.recipient_id=actor and actor in (q.recipient_id,q.requester_id)
 )
 select jsonb_build_object(
   'watches',coalesce((select jsonb_agg(jsonb_build_object('id',w.id,'version',w.version,
     'criteria',w.criteria,'muted',w.muted,'ends',w.ends_at,
     'matches',coalesce((select jsonb_agg(jsonb_build_object('id',lid,'version',lver)
        order by cinema_rank,format_rank,distance,total_paise,published_at,lid)
        from pairs where wid=w.id),'[]')) order by w.created_at desc,w.id)
     from private.watches w where w.scope_id=sid and w.actor_id=actor
       and w.closed_at is null and w.ends_at>clock_timestamp()),'[]'),
   'demand',coalesce((select jsonb_object_agg(lid,n) from
     (select lid,count(distinct subscriber) n from pairs where holder=actor group by lid) counts),'{}'),
   'alerts',coalesce((select jsonb_agg(jsonb_build_object('id',id,'action',action,'watch',wid,
     'listing',lid,'proposal',pid,'read',read_at is not null,'at',created_at)
     order by (read_at is null) desc,(action in ('requested','approved')) desc,created_at desc,id)
     from inbox),'[]')
 ) into extra;
 return base||extra;
end
$$;

grant create on schema sc_internal to slotcycle_reservation;
alter function sc_internal.watch_command(uuid,uuid,text,jsonb,uuid) owner to slotcycle_reservation;
alter function sc_internal.marketplace(uuid,uuid) owner to slotcycle_reservation;
revoke create on schema sc_internal from slotcycle_reservation;
revoke all on function sc_internal.notify_matches(uuid,uuid,uuid),sc_internal.options(jsonb),
 sc_internal.watch_transition(),sc_internal.change_watch(uuid,uuid,text,jsonb),
 sc_internal.watch_command(uuid,uuid,text,jsonb,uuid),sc_internal.marketplace(uuid,uuid)
 from public,anon,authenticated;
grant execute on function sc_internal.notify_matches(uuid,uuid,uuid),sc_internal.options(jsonb),
 sc_internal.change_watch(uuid,uuid,text,jsonb) to slotcycle_reservation;
grant execute on function sc_internal.watch_command(uuid,uuid,text,jsonb,uuid),
 sc_internal.marketplace(uuid,uuid) to authenticated;

create or replace function api.marketplace(expected_scope uuid,expected_actor uuid)
returns jsonb language sql volatile security invoker set search_path='' as $$
 select sc_internal.marketplace(expected_scope,expected_actor)
$$;
create function api.watch_command(expected_scope uuid,expected_actor uuid,operation text,args jsonb,command_key uuid)
returns jsonb language sql volatile security invoker set search_path='' as $$
 select sc_internal.watch_command(expected_scope,expected_actor,operation,args,command_key)
$$;
revoke all on function api.watch_command(uuid,uuid,text,jsonb,uuid) from public,anon,authenticated;
grant execute on function api.watch_command(uuid,uuid,text,jsonb,uuid) to authenticated;
