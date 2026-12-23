begin;
select plan(10);
select ok(not has_function_privilege('authenticated','sc_internal.run_maintenance()','execute')
 and not has_function_privilege('authenticated','sc_internal.remove_listing(uuid,uuid)','execute')
 and not has_function_privilege('authenticated','sc_internal.review_listing(uuid,uuid,text,uuid,integer,text)','execute')
 and not has_function_privilege('anon','api.safety_command(uuid,uuid,text,uuid,integer,text,uuid)','execute')
 and not has_table_privilege('authenticated','private.reports','select')
 and not has_table_privilege('authenticated','private.moderators','insert'),'No direct reports, role changes or cleanup access');
select ok((select count(*)=5 and bool_and(relrowsecurity and relforcerowsecurity)
 from pg_class where relnamespace='private'::regnamespace and relname in
 ('moderators','reports','removal_notices','command_limits','deletion_requests')),'Forced RLS on safety tables');

create temp table people as select i,gen_random_uuid() uid,gen_random_uuid() sess,null::uuid actor,null::uuid sid
 from generate_series(1,6) i;
insert into auth.users(id,is_anonymous) select uid,i>=4 from people;
insert into auth.sessions(id,user_id,created_at,updated_at) select sess,uid,now(),now() from people;
create function pg_temp.as_person(num int) returns void language plpgsql as $$
begin
 perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','session_id',sess,
 'sub',uid,'is_anonymous',i>=4,'app_metadata',jsonb_build_object('provider','google'),
 'user_metadata',jsonb_build_object('role','moderator'))::text,true) from people where i=num;
end
$$;
do $$
declare n int; ctx jsonb;
begin
 for n in 1..6 loop
  perform pg_temp.as_person(n);
  ctx:=api.open_session();
  update people set actor=coalesce(ctx#>>'{actors,member}',ctx#>>'{actors,seeker}')::uuid,
    sid=(ctx->>'scope')::uuid where i=n;
  perform api.marketplace(sid,actor) from people where i=n;
 end loop;
end
$$;
insert into private.moderators(uid) select uid from people where i=3;
create temp table pair as
 select x.sid,x.actor first_actor,y.actor second_actor,z.actor staff,
  a.id first_booking,b.id second_booking
 from people x join people y on y.i=2 join people z on z.i=3
 join private.bookings a on a.owner_id=x.actor and a.sample_slot=4
 join private.bookings b on b.owner_id=y.actor and b.sample_slot=7 where x.i=1;
alter table pair add first_listing uuid,add second_listing uuid,add report_id uuid,add hold_id uuid;
do $$
declare f pair; prefs jsonb:='{"from":"00:00","to":"23:59","near":"","cinemas":[]}';
 cmd uuid:=gen_random_uuid(); res jsonb; pid uuid; entry jsonb;
begin
 select * into strict f from pair;
 perform pg_temp.as_person(1);
 f.first_listing:=(api.swap_command(f.sid,f.first_actor,'publish',
  jsonb_build_object('booking',f.first_booking,'version',0,'criteria',prefs),gen_random_uuid())->>'listing_id')::uuid;
 if api.safety_command(f.sid,f.first_actor,'report',f.first_listing,1,'misuse',gen_random_uuid())->>'code'
   is distinct from 'NO_LONGER_AVAILABLE' then raise exception 'Self report'; end if;
 perform pg_temp.as_person(2);
 f.second_listing:=(api.swap_command(f.sid,f.second_actor,'publish',
  jsonb_build_object('booking',f.second_booking,'version',0,'criteria',prefs),gen_random_uuid())->>'listing_id')::uuid;
 res:=api.safety_command(f.sid,f.second_actor,'report',f.first_listing,1,'misuse',cmd);
 if res->>'ok' is distinct from 'true' or api.safety_command(f.sid,f.second_actor,'report',f.first_listing,1,'misuse',cmd)<>res
 then raise exception 'Report or replay failed %',res; end if;
 if api.safety_command(f.sid,f.second_actor,'report',f.first_listing,1,'duplicate',gen_random_uuid())->>'code'
   is distinct from 'ALREADY_REPORTED' then raise exception 'Duplicate not blocked'; end if;
 if api.safety_command(f.sid,f.second_actor,'report',f.first_listing,1,'duplicate',cmd)->>'code'
   is distinct from 'KEY_REUSED' then raise exception 'Key conflict'; end if;
 select id into strict f.report_id from private.reports where listing_id=f.first_listing;
 if api.marketplace(f.sid,f.second_actor)->'reviews'<>'null'::jsonb then raise exception 'Forged role saw queue'; end if;
 begin
  perform api.safety_command(f.sid,f.second_actor,'remove',f.report_id,1,'misuse',gen_random_uuid());
  raise exception 'Forged moderator accepted';
 exception when insufficient_privilege then null; end;
 pid:=(api.swap_command(f.sid,f.second_actor,'propose',jsonb_build_object('own',f.second_listing,'ownVersion',1,
 'other',f.first_listing,'otherVersion',1),gen_random_uuid())->>'proposal_id')::uuid;
 perform pg_temp.as_person(1);
 f.hold_id:=(api.swap_command(f.sid,f.first_actor,'approve',jsonb_build_object('id',pid,'version',1),gen_random_uuid())->>'reservation_id')::uuid;
 if f.hold_id is null then raise exception 'Missing hold'; end if;
 perform pg_temp.as_person(3);
 entry:=api.marketplace(f.sid,f.staff)#>'{reviews,0}';
 if entry->>'id' is distinct from f.report_id::text or entry::text like '%'||f.second_actor::text||'%'
   or entry#>>'{snapshot,title}' is distinct from 'Last Mile' then raise exception 'Invalid review projection'; end if;
 if api.safety_command(f.sid,f.staff,'remove',f.report_id,1,'misuse',gen_random_uuid())->>'code'
   is distinct from 'STALE_VERSION' then raise exception 'Stale review'; end if;
 res:=api.safety_command(f.sid,f.staff,'remove',f.report_id,2,'misuse',gen_random_uuid());
 if res->>'ok' is distinct from 'true' then raise exception 'Failed removal %',res; end if;
 update pair set first_listing=f.first_listing,second_listing=f.second_listing,report_id=f.report_id,hold_id=f.hold_id;
end
$$;
set constraints all immediate;
set constraints all deferred;
select pass('Report ownership, replay, duplicate, stale review, role and privacy boundaries enforced');
select ok((select state='removed' from private.listings where id=(select first_listing from pair))
 and (select state='active' from private.listings where id=(select second_listing from pair))
 and (select count(*)=2 and bool_and(released_at is not null) from private.allocations where reservation_id=(select hold_id from pair)),
 'Moderation removes a held leg and releases the eligible partner atomically');
select ok((select count(*)=2 from private.removal_notices where listing_id=(select first_listing from pair))
 and (select decision='remove' and decision_reason='misuse' and decided_by=(select staff from pair)
  from private.reports where id=(select report_id from pair)), 'Both participants notified with a recorded private decision');

do $$
declare f pair; x people; n int; key_id uuid; msg text; lid uuid; bid uuid; rid uuid; res jsonb; pid uuid;
begin
 select * into strict f from pair;
 perform pg_temp.as_person(1);
 if api.publish_listing(f.sid,f.first_actor,f.first_booking,4,100,gen_random_uuid())->>'ok' is distinct from 'false'
 then raise exception 'Removed relisted'; end if;
 select id into strict bid from private.bookings where owner_id=f.first_actor and sample_slot=2;
 lid:=(api.publish_listing(f.sid,f.first_actor,bid,0,100,gen_random_uuid())->>'listing_id')::uuid;
 perform pg_temp.as_person(2);
 perform api.safety_command(f.sid,f.second_actor,'report',lid,1,'inaccurate',gen_random_uuid());
 select id into strict rid from private.reports where listing_id=lid;
 perform pg_temp.as_person(3);
 res:=api.safety_command(f.sid,f.staff,'dismiss',rid,1,'accurate',gen_random_uuid());
 if res->>'ok' is distinct from 'true' or (select state from private.listings where id=lid)<>'active'
 then raise exception 'Dismissal changed listing'; end if;
 perform pg_temp.as_person(4);
 select * into strict x from people where i=4;
 if api.safety_command(x.sid,x.actor,'report',lid,1,'misuse',gen_random_uuid())->>'code'
  is distinct from 'NO_LONGER_AVAILABLE' then raise exception 'Guest crossed into shared listings'; end if;
 begin
  perform api.request_account_deletion(x.sid,x.actor);
  raise exception 'Guest requested member deletion';
 exception when insufficient_privilege then null; end;
 for n in 1..4 loop
  perform api.safety_command(x.sid,x.actor,'report',gen_random_uuid(),1,'misuse',gen_random_uuid());
 end loop;
 key_id:=gen_random_uuid();
 begin
  perform api.safety_command(x.sid,x.actor,'report',gen_random_uuid(),1,'misuse',key_id);
  raise exception 'Quota exceeded without rejection';
 exception when sqlstate 'PT429' then
  get stacked diagnostics msg=pg_exception_detail;
  if msg::int not between 1 and 60 then raise exception 'No retry information'; end if;
 end;
 if exists(select from private.receipts where command_key=key_id) then raise exception 'Throttled receipt persisted'; end if;
 perform pg_temp.as_person(2);
 pid:=(api.request_offer(f.sid,f.second_actor,lid,1,gen_random_uuid())->>'proposal_id')::uuid;
 perform pg_temp.as_person(1);
 rid:=(api.approve_proposal(f.sid,f.first_actor,pid,1,gen_random_uuid())->>'reservation_id')::uuid;
 if rid is null then raise exception 'Offer hold missing'; end if;
 perform pg_temp.as_person(2);
 if api.request_account_deletion(f.sid,f.second_actor)->>'status' is distinct from 'queued' then raise exception 'No request'; end if;
 begin
  perform api.open_session();
  raise exception 'Queued user re-entered';
 exception when insufficient_privilege then null; end;
 if (select status from private.reservations where id=rid)<>'cancelled' then raise exception 'Held offer survived deletion'; end if;
end
$$;
select pass('Dismissal, guest isolation, rate-limit rollback and member revocation enforced');
update private.scopes set idle_until=clock_timestamp()-interval '1 minute' where guest_uid in (select uid from people where i in (4,5));
update auth.users set is_anonymous=false where id=(select uid from people where i=5);
do $$ begin perform sc_internal.run_maintenance(); end $$;
set constraints all immediate;
select ok(not exists(select from auth.users where id in (select uid from people where i in (2,4)))
 and not exists(select from auth.sessions where user_id in (select uid from people where i in (2,4))),
 'Expired anonymous identity and queued member removed with sessions');
select ok((select count(*)=2 from auth.users where id in (select uid from people where i in (5,6)))
 and exists(select from private.scopes where guest_uid=(select uid from people where i=6))
 and not exists(select from private.scopes where guest_uid=(select uid from people where i=5)),
 'Upgraded and live guest identities preserved, expired scenarios purged');
select ok((select uid is null from private.actors where id=(select second_actor from pair))
 and not exists(select from private.receipts where actor_id=(select second_actor from pair))
 and not exists(select from private.listings where owner_id=(select second_actor from pair) and swap_preferences is not null)
 and not exists(select from private.reports where reporter=(select second_actor from pair)),
 'Retirement clears actor identity, preferences, receipts and reporter links');
select is(sc_internal.run_maintenance(),'{"members":0,"guests":0}'::jsonb,'Maintenance is repeatable');
select * from finish();
rollback;
