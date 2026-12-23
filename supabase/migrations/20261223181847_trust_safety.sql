-- Phase 5A. Only the application worker sees a report. Moderator assignment
-- and retention are operator-only, independent of user-editable metadata.
create table private.moderators (
 uid uuid primary key references auth.users(id) on delete cascade
);
create table private.reports (
 scope_id uuid not null references private.scopes on delete cascade,
 id uuid not null default gen_random_uuid(),
 listing_id uuid not null,
 reporter uuid,
 reason text not null check(reason in ('inaccurate','duplicate','misuse')),
 snapshot jsonb not null,
 filed_at timestamptz not null default clock_timestamp(),
 decision text check(decision in ('dismiss','remove','superseded')),
 decision_reason text check(decision_reason in ('accurate','insufficient','inaccurate','duplicate','misuse','withdrawn','changed','removed')),
 decided_by uuid,
 decided_at timestamptz,
 primary key(scope_id,id),
 foreign key(scope_id,listing_id) references private.listings(scope_id,id),
 foreign key(scope_id,reporter) references private.actors(scope_id,id),
 foreign key(scope_id,decided_by) references private.actors(scope_id,id),
 check ((decision is null)=(decided_at is null) and (decision is null)=(decision_reason is null))
);
create unique index one_open_report on private.reports(scope_id,listing_id,reporter) where decision is null;
create index review_queue on private.reports(scope_id,filed_at,id) where decision is null;
create index decided_reports on private.reports(decided_at) where decided_at is not null;
create table private.removal_notices (
 scope_id uuid not null references private.scopes on delete cascade,
 id uuid not null default gen_random_uuid(),
 listing_id uuid not null,
 recipient_id uuid not null,
 created_at timestamptz not null default clock_timestamp(),
 read_at timestamptz,
 primary key(scope_id,id),
 unique(scope_id,listing_id,recipient_id),
 foreign key(scope_id,listing_id) references private.listings(scope_id,id),
 foreign key(scope_id,recipient_id) references private.actors(scope_id,id)
);
create index removals_inbox on private.removal_notices(scope_id,recipient_id);
create table private.deletion_requests (
 uid uuid primary key references auth.users(id) on delete cascade,
 requested_at timestamptz not null default clock_timestamp()
);
create table private.command_limits (
 uid uuid not null references auth.users(id) on delete cascade,
 category text not null,
 until_at timestamptz not null,
 used integer not null,
 primary key(uid,category)
);

do $policy$
declare t text;
begin
 foreach t in array array['moderators','reports','removal_notices','deletion_requests','command_limits'] loop
  execute format('revoke all on private.%I from public, anon, authenticated',t);
  execute format('alter table private.%I enable row level security',t);
  execute format('alter table private.%I force row level security',t);
 end loop;
end
$policy$;
create policy worker_reports on private.reports to slotcycle_reservation
 using(scope_id=(select sc_internal.reservation_scope()));
create policy worker_notices on private.removal_notices to slotcycle_reservation
 using(scope_id=(select sc_internal.reservation_scope()));
create policy assigned_moderator on private.moderators for select to slotcycle_reservation
 using(uid=(select sc_internal.caller_id()));
create policy own_deletion on private.deletion_requests for insert to slotcycle_reservation
 with check(uid=(select sc_internal.caller_id()));
create policy own_limits on private.command_limits to slotcycle_reservation,slotcycle_identity
 using(uid=(select sc_internal.caller_id()));
grant select on private.moderators to slotcycle_reservation;
grant select,insert on private.reports,private.removal_notices to slotcycle_reservation;
grant update(decision,decision_reason,decided_by,decided_at) on private.reports to slotcycle_reservation;
grant update(read_at) on private.removal_notices to slotcycle_reservation;
grant insert on private.deletion_requests to slotcycle_reservation;
grant select,insert,update on private.command_limits to slotcycle_reservation,slotcycle_identity;

-- Serialize rare account retirement against in-flight marketplace commands.
-- The role can lock a shared scope but has no policy permitting a new value.
create policy shared_scope_lock on private.scopes for update to slotcycle_reservation
 using(kind='shared' and (select sc_internal.caller_id()) is not null
   and sc_internal.claims()->'is_anonymous'='false'::jsonb
   and sc_internal.claims()#>>'{app_metadata,provider}'='google') with check(false);
create or replace function sc_internal.assert_actor(sid uuid,actor uuid) returns void
language plpgsql volatile security invoker set search_path='' as $$
begin
 perform 1 from private.scopes where id=sid for share;
 if not found or not exists (
  select from private.actors a join private.scopes s on s.id=a.scope_id
  where a.scope_id=sid and a.id=actor and a.uid=sc_internal.caller_id()
    and a.persona=coalesce(s.active_persona,'member')
 ) then raise exception 'Session unavailable' using errcode='42501'; end if;
end
$$;

-- Charge once at the end of a new command. Replays do not update receipts.
-- A limit exception rolls the entire command back, including its receipt.
create function sc_internal.charge_command() returns trigger
language plpgsql security invoker set search_path='' as $$
declare
 op text; bucket text; allowance integer; stamp timestamptz:=clock_timestamp();
 used_now integer; expires timestamptz;
begin
 if tg_table_name='scopes' then
  bucket:='demo'; allowance:=6;
 else
  op:=case when new.intent->>0 in ('watch','swap','safety') then new.intent->>1 else new.intent->>0 end;
  if op='report' then bucket:='report'; allowance:=5;
  elsif op in ('publish','revise','save') then bucket:='list'; allowance:=15;
  elsif op in ('request','propose') then bucket:='request'; allowance:=20;
  else bucket:='actions'; allowance:=180; end if;
 end if;
 insert into private.command_limits as q(uid,category,until_at,used)
 values(sc_internal.caller_id(),bucket,stamp+interval '1 minute',1)
 on conflict(uid,category) do update set
  used=case when q.until_at<=stamp then 1 else q.used+1 end,
  until_at=case when q.until_at<=stamp then excluded.until_at else q.until_at end
 returning used,until_at into used_now,expires;
 if used_now>allowance then
  raise sqlstate 'PT429' using message='RATE_LIMITED',
   detail=greatest(1,ceil(extract(epoch from expires-clock_timestamp())))::text;
 end if;
 return new;
end
$$;
create trigger limit_writes after update of response on private.receipts
 for each row when (old.response is null and new.response is not null) execute function sc_internal.charge_command();
create trigger limit_demo after insert on private.scopes
 for each row when (new.kind='demo') execute function sc_internal.charge_command();

alter table private.listings drop constraint listings_state_check,
 add constraint listings_state_check check(state in ('active','held','completed','expired','withdrawn','removed'));
alter table private.proposals drop constraint proposals_reason_check,
 add constraint proposals_reason_check check(reason in ('conflict','expired','cancelled','changed','withdrawn','declined','removed'));
alter table private.events drop constraint events_action_check,
 add constraint events_action_check check(action in ('requested','approved','conflict','completed','cancelled','expired','changed','withdrawn','declined','removed'));
-- Never let a report about old terms follow a withdrawal or material edit.
create function sc_internal.resolve_old_reports() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
 if old.state in ('removed','completed') and new.swap_preferences is null and old.swap_preferences is not null
   and to_jsonb(new)-'swap_preferences'=to_jsonb(old)-'swap_preferences'
   and current_user='postgres' then return new; end if;
 if old.state in ('removed','completed') then raise exception 'Final listing' using errcode='23514'; end if;
 if new.state='withdrawn' or new.total_paise<>old.total_paise or new.swap_preferences is distinct from old.swap_preferences then
  update private.reports set decision='superseded',decided_at=clock_timestamp(),
   decision_reason=case when new.state='withdrawn' then 'withdrawn' else 'changed' end
  where scope_id=new.scope_id and listing_id=new.id and decision is null;
 end if;
 return new;
end
$$;
-- Only operator-side redaction can change preferences on a final row.
drop trigger final_listing on private.listings;
create trigger resolve_old_reports before update on private.listings
 for each row execute function sc_internal.resolve_old_reports();

create function sc_internal.is_moderator() returns boolean
language sql stable security invoker set search_path='' as $$
 select sc_internal.claims()->'is_anonymous'='false'::jsonb
 and exists(select from private.moderators where uid=sc_internal.caller_id())
$$;

-- Called only after lock_swap() or an exclusive scope lock. Emit notices
-- before closing proposals, while the full participant set is still known.
create function sc_internal.remove_listing(sid uuid,lid uuid) returns void
language plpgsql volatile security invoker set search_path='' as $$
declare h private.reservations; stamp timestamptz;
begin
 insert into private.removal_notices(scope_id,listing_id,recipient_id)
 select sid,lid,owner_id from private.listings where scope_id=sid and id=lid
 union select sid,lid,requester_id from private.proposals where scope_id=sid and lid in (target_id,counter_id) and state in ('approved','pending')
 union select sid,lid,recipient_id from private.proposals where scope_id=sid and lid in (target_id,counter_id) and state in ('approved','pending')
 on conflict do nothing;
 select * into h from private.reservations where scope_id=sid and lid in (listing_id,counter_id) and status='held';
 stamp:=clock_timestamp();
 if found then
  perform sc_internal.finish_hold(h,case when stamp>=h.expires_at then 'expired' else 'cancelled' end,stamp,h.expires_at);
 end if;
 perform sc_internal.close_pending(sid,lid,'removed',stamp);
 update private.listings set state='removed',version=version+1
 where scope_id=sid and id=lid and state in ('active','expired');
 if not found then raise exception 'Cannot remove final booking' using errcode='23514'; end if;
end
$$;

create function sc_internal.review_listing(sid uuid,actor uuid,op text,subject uuid,expected integer,reason_code text)
returns jsonb language plpgsql volatile security invoker set search_path='' as $$
declare
 lid uuid; bid uuid; l private.listings; r private.reports; snap jsonb;
 unavailable constant jsonb:='{"ok":false,"code":"NO_LONGER_AVAILABLE"}';
 stale constant jsonb:='{"ok":false,"code":"STALE_VERSION"}';
begin
 if op='read' then
  update private.removal_notices set read_at=clock_timestamp()
   where scope_id=sid and id=subject and recipient_id=actor and read_at is null;
  return '{"ok":true}';
 elsif op='report' then
  lid:=subject;
 else
  if sc_internal.is_moderator() is not true then raise exception 'Review unavailable' using errcode='42501'; end if;
  select listing_id into lid from private.reports where scope_id=sid and id=subject and decision is null;
 end if;
 select booking_id into bid from private.listings where scope_id=sid and id=lid;
 if not found then return unavailable; end if;
 if not sc_internal.lock_swap(sid,array[bid]) then return stale; end if;
 perform sc_internal.assert_actor(sid,actor);
 select * into strict l from private.listings where scope_id=sid and id=lid;
 if op='report' then
  if l.owner_id=actor or l.state not in ('active','held')
    or not exists(select from private.eligible_actors where scope_id=sid and id=l.owner_id)
    or not (
     (l.state='active' and l.swap_preferences is null)
     or exists(select from private.swap_candidates where scope_id=sid and owner_id=actor and other=lid)
     or exists(select from private.proposals where scope_id=sid and lid in (target_id,counter_id)
       and actor in (requester_id,recipient_id) and state in ('pending','approved'))
    ) then return unavailable; end if;
  if expected<>l.version then return stale; end if;
  select jsonb_build_object('title',b.title,'theatre',b.theatre,'startsAt',floor(extract(epoch from b.starts_at)*1000)::bigint,
    'count',b.seat_count,'totalPaise',l.total_paise,'swap',l.swap_preferences is not null,'version',l.version)
  into snap from private.sample_shows b where b.scope_id=sid and b.id=bid and b.starts_at>clock_timestamp()+interval '15 minutes';
  if snap is null then return unavailable; end if;
  insert into private.reports(scope_id,listing_id,reporter,reason,snapshot)
   values(sid,lid,actor,reason_code,snap) on conflict do nothing;
  if not found then return '{"ok":false,"code":"ALREADY_REPORTED"}'; end if;
  return '{"ok":true}';
 end if;
 select * into r from private.reports where scope_id=sid and id=subject and decision is null for update;
 if not found or actor=l.owner_id or actor=r.reporter then return unavailable; end if;
 if l.version<>expected then return stale; end if;
 if op='remove' then
  if l.state not in ('active','held') then return unavailable; end if;
  perform sc_internal.remove_listing(sid,l.id);
 end if;
 update private.reports set decision=op,decided_at=clock_timestamp(),decision_reason=reason_code,decided_by=actor
 where scope_id=sid and id=subject;
 if op='remove' then
  update private.reports set decision='superseded',decision_reason='removed',decided_at=clock_timestamp(),decided_by=actor
   where scope_id=sid and listing_id=lid and decision is null;
 end if;
 return '{"ok":true}';
end
$$;

create function sc_internal.safety_command(sid uuid,actor uuid,op text,subject uuid,expected integer,reason_code text,token uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare intent_in jsonb:=jsonb_build_array('safety',op,subject,expected,reason_code); result jsonb; receipt private.receipts;
begin
 perform sc_internal.assert_actor(sid,actor);
 if (op in ('dismiss','remove') and sc_internal.is_moderator() is not true) then
  raise exception 'Review unavailable' using errcode='42501';
 end if;
 if subject is null or token is null or expected is null or expected<1 or (
  (op in ('report','remove') and reason_code in ('inaccurate','duplicate','misuse'))
  or (op='dismiss' and reason_code in ('accurate','insufficient'))
  or (op='read' and reason_code='read')) is not true
 then return '{"ok":false,"code":"INVALID_REPORT"}'; end if;
 insert into private.receipts(scope_id,actor_id,command_key,intent) values(sid,actor,token,intent_in) on conflict do nothing;
 if not found then
  perform sc_internal.assert_actor(sid,actor);
  select * into strict receipt from private.receipts where scope_id=sid and actor_id=actor and command_key=token;
  if receipt.intent<>intent_in then return '{"ok":false,"code":"KEY_REUSED"}'; end if;
  return receipt.response;
 end if;
 result:=sc_internal.review_listing(sid,actor,op,subject,expected,reason_code);
 update private.receipts set response=result where scope_id=sid and actor_id=actor and command_key=token;
 return result;
end
$$;

create function api.safety_command(expected_scope uuid,expected_actor uuid,operation text,subject_id uuid,
 expected_version integer,reason_code text,command_key uuid)
returns jsonb language sql volatile security invoker set search_path='' as $$
 select sc_internal.safety_command(expected_scope,expected_actor,operation,subject_id,expected_version,reason_code,command_key)
$$;

-- Historical allocations retain anonymous participant IDs. The association
-- to Auth is erased during retirement. No client may update an actor.
alter table private.actors alter column uid drop not null,
 add constraint demo_requires_identity check(kind='shared' or uid is not null);

-- Block every existing session as soon as a deletion request commits.
create or replace view private.current_subject with (security_barrier=true) as
select s.user_id from auth.sessions s join auth.users u on u.id=s.user_id
where s.id=nullif(sc_internal.claims()->>'session_id','')::uuid
 and s.user_id=nullif(sc_internal.claims()->>'sub','')::uuid
 and sc_internal.claims()->>'role'='authenticated'
 and to_jsonb(u.is_anonymous)=sc_internal.claims()->'is_anonymous'
 and (s.not_after is null or s.not_after>statement_timestamp())
 and u.deleted_at is null and (u.banned_until is null or u.banned_until<=statement_timestamp())
 and not exists(select from private.deletion_requests d where d.uid=s.user_id);

create function sc_internal.request_deletion(sid uuid,actor uuid) returns jsonb
language plpgsql volatile security definer set search_path='' as $$
declare l record; h private.reservations; p private.proposals; stamp timestamptz;
begin
 -- Take the exclusive lock first. No promotion from a shared lock.
 perform 1 from private.scopes where id=sid and kind='shared' for update;
 if not found then raise exception 'Member required' using errcode='42501'; end if;
 perform sc_internal.assert_actor(sid,actor);
 for l in select id from private.listings where scope_id=sid and owner_id=actor and state in ('active','held') order by id loop
  perform sc_internal.remove_listing(sid,l.id);
  update private.reports set decision='superseded',decision_reason='removed',decided_at=clock_timestamp()
   where scope_id=sid and listing_id=l.id and decision is null;
 end loop;
 -- Remaining holds and requests are for another member's offer.
 for h in select r.* from private.reservations r join private.proposals q on q.scope_id=r.scope_id and q.id=r.proposal_id
  where r.scope_id=sid and q.requester_id=actor and r.status='held' order by r.id loop
  stamp:=clock_timestamp();
  perform sc_internal.finish_hold(h,case when stamp>=h.expires_at then 'expired' else 'cancelled' end,stamp,h.expires_at);
 end loop;
 for p in update private.proposals set state='closed',reason='withdrawn',version=version+1
  where scope_id=sid and requester_id=actor and state='pending' returning * loop
  perform sc_internal.record_transition(p,'withdrawn',clock_timestamp());
 end loop;
 update private.watches set closed_at=clock_timestamp() where scope_id=sid and actor_id=actor and closed_at is null;
 insert into private.deletion_requests(uid) values(sc_internal.caller_id());
 return '{"ok":true,"status":"queued"}';
end
$$;
create function api.request_account_deletion(expected_scope uuid,expected_actor uuid)
returns jsonb language sql volatile security invoker set search_path='' as $$
 select sc_internal.request_deletion(expected_scope,expected_actor)
$$;

-- Operator-only function in the dedicated SlotCycle database. No definer
-- privileges or identity argument. Process at most one member per invocation.
create function sc_internal.run_maintenance() returns jsonb
language plpgsql volatile security invoker set search_path='' as $$
declare env private.scopes; who uuid; member_id uuid; shared_id uuid; guests integer:=0; retired integer:=0;
begin
 for env in select * from private.scopes where kind='demo' and idle_until<=clock_timestamp()
   order by idle_until,id limit 25 for update skip locked loop
  perform 1 from auth.users where id=env.guest_uid and is_anonymous is true for update skip locked;
  if found then
   delete from private.scopes where id=env.id and kind='demo' and idle_until<=clock_timestamp();
   if found then
    delete from auth.users where id=env.guest_uid and is_anonymous is true;
    guests:=guests+1;
   end if;
  elsif exists(select from auth.users where id=env.guest_uid and is_anonymous is false) then
   -- An upgraded identity keeps its member account.
   delete from private.scopes where id=env.id and kind='demo';
  end if;
 end loop;
 select uid into who from private.deletion_requests order by requested_at limit 1 for update skip locked;
 if found then
  select id into strict shared_id from private.scopes where kind='shared' for update;
  select id into strict member_id from private.actors where scope_id=shared_id and uid=who and persona='member';
  perform 1 from auth.users where id=who and is_anonymous is false for update;
  if not found then raise exception 'Unexpected account type'; end if;
  delete from private.scopes where guest_uid=who and kind='demo';
  delete from private.match_alerts where scope_id=shared_id and recipient_id=member_id;
  delete from private.swap_match_alerts where scope_id=shared_id and recipient_id=member_id;
  delete from private.removal_notices where scope_id=shared_id and recipient_id=member_id;
  delete from private.alerts where scope_id=shared_id and recipient_id=member_id;
  delete from private.receipts where scope_id=shared_id and actor_id=member_id;
  update private.proposals set watch_id=null,watch_version=null where scope_id=shared_id and requester_id=member_id and watch_id is not null;
  delete from private.watches where scope_id=shared_id and actor_id=member_id;
  update private.reports set reporter=null where scope_id=shared_id and reporter=member_id;
  update private.reports set decided_by=null where scope_id=shared_id and decided_by=member_id;
  -- Erase the retired actor's private time and venue preferences as well.
  update private.listings set swap_preferences=null
    where scope_id=shared_id and owner_id=member_id and swap_preferences is not null;
  update private.actors set uid=null where id=member_id and scope_id=shared_id;
  delete from auth.users where id=who and is_anonymous is false;
  retired:=1;
 end if;
 delete from private.receipts where created_at<clock_timestamp()-interval '7 days'
   and scope_id=(select id from private.scopes where kind='shared');
 delete from private.reports where decided_at<clock_timestamp()-interval '30 days';
 delete from private.command_limits where until_at<clock_timestamp()-interval '1 day';
 return jsonb_build_object('guests',guests,'members',retired);
end
$$;

-- Add a private queue to the authenticated snapshot only for an assigned
-- shared actor. No identity fields or unfiltered swap preferences leave SQL.
alter function sc_internal.marketplace(uuid,uuid) rename to marketplace_swaps;
revoke execute on function sc_internal.marketplace_swaps(uuid,uuid) from authenticated;
create function sc_internal.marketplace(sid uuid,actor uuid) returns jsonb
language plpgsql volatile security definer set search_path='' as $$
declare base jsonb; notices jsonb; queue jsonb;
begin
 perform sc_internal.assert_actor(sid,actor);
 base:=sc_internal.marketplace_swaps(sid,actor);
 select coalesce(jsonb_agg(jsonb_build_object('id',n.id,'listing',n.listing_id,'action','removed',
  'read',n.read_at is not null,'at',n.created_at,'watch',null,'proposal',null,'mine',l.owner_id=actor,
  'title',b.title) order by n.created_at desc),'[]') into notices
 from private.removal_notices n join private.listings l on l.scope_id=n.scope_id and l.id=n.listing_id
 join private.sample_shows b on b.scope_id=l.scope_id and b.id=l.booking_id
 where n.scope_id=sid and n.recipient_id=actor;
 if sc_internal.is_moderator() then
  select coalesce(jsonb_agg(to_jsonb(q) order by q.filed,q.id),'[]') into queue from (
   select r.id,r.reason,r.snapshot,r.filed_at filed,l.state,l.version
   from private.reports r join private.listings l on l.scope_id=r.scope_id and l.id=r.listing_id
   where r.scope_id=sid and r.decision is null and l.owner_id<>actor and r.reporter is distinct from actor
   order by r.filed_at,r.id limit 30
  ) q;
 end if;
 return base||jsonb_build_object('reviews',queue,'alerts',notices||(base->'alerts'));
end
$$;
create or replace function api.marketplace(expected_scope uuid,expected_actor uuid)
returns jsonb language sql volatile security invoker set search_path='' as $$
 select sc_internal.marketplace(expected_scope,expected_actor)
$$;

grant create on schema sc_internal to slotcycle_reservation;
alter function sc_internal.marketplace(uuid,uuid) owner to slotcycle_reservation;
alter function sc_internal.safety_command(uuid,uuid,text,uuid,integer,text,uuid) owner to slotcycle_reservation;
alter function sc_internal.request_deletion(uuid,uuid) owner to slotcycle_reservation;
revoke create on schema sc_internal from slotcycle_reservation;
revoke all on function sc_internal.charge_command(),sc_internal.is_moderator(),sc_internal.resolve_old_reports(),
 sc_internal.remove_listing(uuid,uuid),sc_internal.review_listing(uuid,uuid,text,uuid,integer,text),
 sc_internal.run_maintenance(),sc_internal.marketplace(uuid,uuid),sc_internal.request_deletion(uuid,uuid),
 sc_internal.safety_command(uuid,uuid,text,uuid,integer,text,uuid),
 api.safety_command(uuid,uuid,text,uuid,integer,text,uuid),api.request_account_deletion(uuid,uuid)
 from public,anon,authenticated;
grant execute on function sc_internal.is_moderator(),sc_internal.remove_listing(uuid,uuid),
 sc_internal.review_listing(uuid,uuid,text,uuid,integer,text) to slotcycle_reservation;
grant execute on function sc_internal.marketplace(uuid,uuid),sc_internal.request_deletion(uuid,uuid),
 sc_internal.safety_command(uuid,uuid,text,uuid,integer,text,uuid),
 api.safety_command(uuid,uuid,text,uuid,integer,text,uuid),api.request_account_deletion(uuid,uuid)
 to authenticated;

-- Retain completed history for the other participant after retirement.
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
