begin;
select plan(9);
select ok(not has_function_privilege('anon','api.swap_command(uuid,uuid,text,jsonb,uuid)','execute')
 and not has_function_privilege('authenticated','sc_internal.apply_swap(uuid,uuid,text,jsonb)','execute')
 and not has_function_privilege('authenticated','sc_internal.lock_swap(uuid,uuid[])','execute')
 and not has_table_privilege('authenticated','private.swap_match_alerts','select'),
 'Swap internals and preferences are private');
insert into auth.users(id,is_anonymous) values('00000000-0000-4000-8000-000000000014',true);
insert into auth.sessions(id,user_id,created_at,updated_at) values
 ('10000000-0000-4000-8000-000000000014','00000000-0000-4000-8000-000000000014',now(),now());
set local request.jwt.claims='{"role":"authenticated","sub":"00000000-0000-4000-8000-000000000014","session_id":"10000000-0000-4000-8000-000000000014","is_anonymous":true}';
create temp table swap_fixture as
 with ctx as materialized (select api.open_session() j)
 select (j->>'scope')::uuid sid,(j#>>'{actors,seeker}')::uuid seeker,
 (j#>>'{actors,holder}')::uuid holder from ctx;
alter table swap_fixture add column a uuid,add column b uuid,add column al uuid,add column bl uuid,
 add column pid uuid,add column rid uuid,add column approval_key uuid default gen_random_uuid();

do $test$
declare f swap_fixture; c jsonb:='{"from":"00:00","to":"23:59","near":"","cinemas":[]}'; result jsonb;
begin
 select * into strict f from swap_fixture;
 perform api.marketplace(f.sid,f.seeker);
 perform api.switch_demo(f.sid,f.holder);
 perform api.marketplace(f.sid,f.holder);
 if exists(select from private.bookings where scope_id=f.sid and owner_id=f.holder and sample_slot=7) then raise exception 'Alternate fixture leaked into holder wallet'; end if;
 perform api.switch_demo(f.sid,f.seeker);
 select id into strict f.a from private.bookings where scope_id=f.sid and owner_id=f.seeker and sample_slot=7;
 select id into strict f.b from private.bookings where scope_id=f.sid and owner_id=f.holder and sample_slot=4;
 result:=api.swap_command(f.sid,f.seeker,'publish',jsonb_build_object('booking',f.a,'version',0,'criteria',c),gen_random_uuid());
 f.al:=(result->>'listing_id')::uuid;
 perform api.switch_demo(f.sid,f.holder);
 result:=api.swap_command(f.sid,f.holder,'publish',jsonb_build_object('booking',f.b,'version',0,
   'criteria',c||'{"from":"23:00"}'),gen_random_uuid());
 f.bl:=(result->>'listing_id')::uuid;
 if jsonb_array_length(api.marketplace(f.sid,f.holder)->'swapMatches')<>0
 then raise exception 'One-way compatibility matched'; end if;
 result:=api.swap_command(f.sid,f.holder,'revise',jsonb_build_object('booking',f.b,'version',1,'criteria',c),gen_random_uuid());
 if result->>'version' is distinct from '2' then raise exception 'Preference revision failed: %',result; end if;
 if jsonb_array_length(api.marketplace(f.sid,f.holder)->'swapMatches')<>1
 then raise exception 'Reciprocal compatibility missing'; end if;
 perform api.marketplace(f.sid,f.holder);
 if (select count(*) from private.swap_match_alerts where scope_id=f.sid and recipient_id=f.holder)<>1
 then raise exception 'Duplicate or missing alert'; end if;
 if exists(select from jsonb_array_elements(api.marketplace(f.sid,f.holder)->'offers') x where x->>'id'=f.al::text)
 then raise exception 'Swap exposed as sale'; end if;
 if api.request_offer(f.sid,f.holder,f.al,1,gen_random_uuid())->>'code' is distinct from 'NO_LONGER_AVAILABLE'
 then raise exception 'Sale request accepted for swap'; end if;
 perform api.switch_demo(f.sid,f.seeker);
 result:=api.swap_command(f.sid,f.seeker,'propose',jsonb_build_object('own',f.al,'ownVersion',1,'other',f.bl,'otherVersion',2),gen_random_uuid());
 f.pid:=(result->>'proposal_id')::uuid;
 if f.pid is null then raise exception 'Proposal failed: %',result; end if;
 perform api.switch_demo(f.sid,f.holder);
 result:=api.swap_command(f.sid,f.holder,'propose',jsonb_build_object('own',f.bl,'ownVersion',2,'other',f.al,'otherVersion',1),gen_random_uuid());
 if result->>'proposal_id' is distinct from f.pid::text then raise exception 'Reverse pair duplicated'; end if;
 if api.approve_proposal(f.sid,f.holder,f.pid,1,gen_random_uuid())->>'code' is distinct from 'NO_LONGER_AVAILABLE'
 then raise exception 'Single-leg approval accepted'; end if;
 update swap_fixture set a=f.a,b=f.b,al=f.al,bl=f.bl,pid=f.pid;
end
$test$;
select pass('Both directions, versioned matching, deduplication and sale isolation');
select is((select count(*) from private.proposals where scope_id=(select sid from swap_fixture) and counter_id is not null),1::bigint,'One unordered live proposal');

-- Fault during the second allocation must roll back the first, hold, receipt,
-- and state changes, not merely report a failed response.
create function pg_temp.fail_second_leg() returns trigger language plpgsql set search_path='' as $$
begin
 if new.leg=2 then raise exception 'Injected second-leg failure' using errcode='P0472'; end if;
 return new;
end
$$;
create trigger fail_second_leg before insert on private.allocations for each row execute function pg_temp.fail_second_leg();
do $test$ begin
 begin
  perform api.swap_command(sid,holder,'approve',jsonb_build_object('id',pid,'version',1),approval_key) from swap_fixture;
  raise exception 'Failure did not fire';
 exception when sqlstate 'P0472' then null; end;
end $test$;
drop trigger fail_second_leg on private.allocations;
select ok(not exists(select from private.reservations where scope_id=(select sid from swap_fixture))
 and not exists(select from private.allocations where scope_id=(select sid from swap_fixture))
 and not exists(select from private.receipts where command_key=(select approval_key from swap_fixture))
 and (select state='pending' from private.proposals where id=(select pid from swap_fixture)),
 'Second-leg failure rolled back all writes');
update swap_fixture set rid=(api.swap_command(sid,holder,'approve',jsonb_build_object('id',pid,'version',1),approval_key)->>'reservation_id')::uuid;
set constraints all immediate;
set constraints all deferred;
select ok((select count(*)=2 from private.allocations where reservation_id=(select rid from swap_fixture) and released_at is null)
 and (select count(*)=2 from private.listings where id in ((select al from swap_fixture),(select bl from swap_fixture)) and state='held'),
 'Approval reserves exactly both bookings');
do $test$
begin
 begin
  delete from private.allocations where reservation_id=(select rid from swap_fixture) and leg=2;
  set constraints all immediate;
  raise exception 'Missing counter allocation accepted';
 exception when foreign_key_violation then null; end;
end
$test$;
select pass('Deferred foreign keys forbid a missing counter leg');

-- Restore the same hold before testing cancellation by the other participant.
savepoint requester_cancel;
do $test$
declare f swap_fixture; result jsonb;
begin
 select * into strict f from swap_fixture;
 perform api.switch_demo(f.sid,f.seeker);
 result:=api.swap_command(f.sid,f.seeker,'cancel',jsonb_build_object('id',f.rid,'version',1),gen_random_uuid());
 if result->>'status' is distinct from 'cancelled'
   or (select count(*) from private.allocations where reservation_id=f.rid and released_at is not null)<>2
   or (select count(*) from private.listings where id in (f.al,f.bl) and state='active')<>2
   or not exists(select from jsonb_array_elements(api.marketplace(f.sid,f.seeker)->'activity') item
     where item->>'id'=f.pid::text and item#>>'{timeline,2,action}'='cancelled')
 then raise exception 'Requester did not release the pair with recorded history'; end if;
end
$test$;
rollback to requester_cancel;
select pass('Requester can cancel both legs with a recorded timeline');

do $test$
declare f swap_fixture; result jsonb;
begin
 select * into strict f from swap_fixture;
 if api.swap_command(f.sid,f.holder,'confirm',jsonb_build_object('id',f.rid,'version',1),gen_random_uuid())->>'code'
 is distinct from 'NO_LONGER_AVAILABLE' then raise exception 'Wrong participant confirmed'; end if;
 result:=api.swap_command(f.sid,f.holder,'cancel',jsonb_build_object('id',f.rid,'version',1),gen_random_uuid());
 if result->>'status' is distinct from 'cancelled' then raise exception 'Cancel failed: %',result; end if;
 if (select count(*) from private.allocations where reservation_id=f.rid and released_at is not null)<>2
 then raise exception 'Partial release'; end if;
 perform api.switch_demo(f.sid,f.seeker);
 result:=api.swap_command(f.sid,f.seeker,'propose',jsonb_build_object('own',f.al,'ownVersion',3,'other',f.bl,'otherVersion',4),gen_random_uuid());
 f.pid:=(result->>'proposal_id')::uuid;
 perform api.switch_demo(f.sid,f.holder);
 result:=api.swap_command(f.sid,f.holder,'approve',jsonb_build_object('id',f.pid,'version',1),gen_random_uuid());
 f.rid:=(result->>'reservation_id')::uuid;
 if f.rid is null then raise exception 'Second hold failed: %',result; end if;
 update private.reservations set approved_at=clock_timestamp()-interval '6 minutes',expires_at=clock_timestamp()-interval '1 minute 1 second' where id=f.rid;
 perform api.switch_demo(f.sid,f.seeker);
 if api.swap_command(f.sid,f.seeker,'confirm',jsonb_build_object('id',f.rid,'version',1),gen_random_uuid())->>'code'
 is distinct from 'HOLD_EXPIRED' then raise exception 'Late confirm accepted'; end if;
 if (select count(*) from private.allocations where reservation_id=f.rid and released_at is not null)<>2
 then raise exception 'Partial expiry release'; end if;
 update swap_fixture set rid=f.rid,pid=f.pid;
end
$test$;
set constraints all immediate;
set constraints all deferred;
select ok((select count(*)=2 from private.listings where id in ((select al from swap_fixture),(select bl from swap_fixture)) and state='active'),
 'Cancellation and expiry reopen both eligible legs');
do $test$
declare f swap_fixture; result jsonb; token uuid:=gen_random_uuid();
begin
 select * into strict f from swap_fixture;
 result:=api.swap_command(f.sid,f.seeker,'propose',jsonb_build_object('own',f.al,'ownVersion',5,'other',f.bl,'otherVersion',6),gen_random_uuid());
 f.pid:=(result->>'proposal_id')::uuid;
 perform api.switch_demo(f.sid,f.holder);
 result:=api.swap_command(f.sid,f.holder,'approve',jsonb_build_object('id',f.pid,'version',1),gen_random_uuid());
 f.rid:=(result->>'reservation_id')::uuid;
 perform api.switch_demo(f.sid,f.seeker);
 result:=api.swap_command(f.sid,f.seeker,'confirm',jsonb_build_object('id',f.rid,'version',1),token);
 if result->>'status' is distinct from 'completed' or result is distinct from api.swap_command(f.sid,f.seeker,'confirm',
 jsonb_build_object('id',f.rid,'version',1),token) then raise exception 'Completion or replay failed: %',result; end if;
 if api.swap_command(f.sid,f.seeker,'cancel',jsonb_build_object('id',f.rid,'version',2),gen_random_uuid())->>'code'
 is distinct from 'NO_LONGER_AVAILABLE' then raise exception 'Completed swap cancelled'; end if;
end
$test$;
set constraints all immediate;
select ok((select count(*)=2 from private.listings where id in ((select al from swap_fixture),(select bl from swap_fixture)) and state='completed')
 and (select count(*)=2 from private.allocations where scope_id=(select sid from swap_fixture) and released_at is null),
 'Requester confirmation consumes both bookings permanently');
select * from finish();
rollback;
