begin;
select plan(12);
select ok((select count(*) = 8 and bool_and(c.relrowsecurity and c.relforcerowsecurity)
  from pg_class c where c.relnamespace = 'private'::regnamespace
    and c.relname in ('bookings','listings','proposals','reservations','allocations','receipts','events','alerts')),
  'RLS enforced on all offer tables');
select ok(not exists (
  select from pg_class c cross join (values ('authenticated'),('anon')) r(name)
  where c.relnamespace = 'private'::regnamespace and c.relkind in ('r','v')
    and has_any_column_privilege(r.name::name,c.oid,'SELECT,INSERT,UPDATE,REFERENCES')
), 'No client column access to private records');
select ok((select not (rolsuper or rolcanlogin or rolbypassrls)
  from pg_roles where rolname = 'slotcycle_reservation')
  and not pg_has_role('authenticated','slotcycle_reservation','MEMBER')
  and not has_schema_privilege('slotcycle_reservation','sc_internal','CREATE')
  and not has_table_privilege('slotcycle_reservation','auth.users','SELECT'),
  'Reservation worker is restricted');
select ok(not has_function_privilege('anon','api.approve_proposal(uuid,uuid,uuid,integer,uuid)','EXECUTE')
  and not has_function_privilege('authenticated','sc_internal.apply_offer(text,uuid,uuid,uuid,integer)','EXECUTE')
  and not has_function_privilege('authenticated','sc_internal.offer_view(uuid,uuid,uuid)','EXECUTE'),
  'Internal transitions and projections cannot be invoked by clients');

insert into auth.users(id,is_anonymous) values ('00000000-0000-4000-8000-000000000004',true);
insert into auth.sessions(id,user_id,created_at,updated_at) values
  ('10000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-000000000004',now(),now());
set local request.jwt.claims = '{"role":"authenticated","sub":"00000000-0000-4000-8000-000000000004","session_id":"10000000-0000-4000-8000-000000000004","is_anonymous":true}';

create temp table fixture as
  with ctx as materialized (select api.open_session() j)
  select (j->>'scope')::uuid sid, (j#>>'{actors,seeker}')::uuid seeker,
    (j#>>'{actors,holder}')::uuid holder, gen_random_uuid() approval_key from ctx;
alter table fixture add column lid uuid, add column pid uuid, add column rid uuid;
update fixture set lid = (api.demo_offer(sid,seeker)->>'listing_id')::uuid;

do $test$
declare f fixture;
begin
  select * into strict f from fixture;
  begin
    update private.listings set total_paise = face_value_paise+1 where scope_id = f.sid;
    raise exception 'Allowed an above-face-value listing';
  exception when check_violation then null; end;
  begin
    insert into private.listings(scope_id,booking_id,owner_id,face_value_paise,total_paise)
      values (f.sid,f.sid,f.holder,50000,1);
    raise exception 'Allowed two live offers';
  exception when unique_violation then null; end;
  begin
    insert into private.proposals(scope_id,target_id,recipient_id,requester_id,listing_version,quoted_paise)
      values (f.sid,f.lid,f.holder,f.holder,1,45000);
    raise exception 'Allowed a self request';
  exception when check_violation then null; end;
  begin
    insert into private.bookings(scope_id,owner_id,starts_at,seat_count,face_value_paise)
      select id,f.holder,clock_timestamp()+interval '2 hours',2,50000 from private.scopes where kind='shared';
    raise exception 'Allowed cross-scope booking ownership';
  exception when foreign_key_violation then null; end;
end
$test$;
select pass('Face-value, one live offer, distinct participants and tenant FKs enforced');

-- Simulate a material price edit by the trusted fixture owner.
update fixture set pid = (api.request_offer(sid,seeker,lid,1,gen_random_uuid())->>'proposal_id')::uuid;
update private.listings set version=2,total_paise=46000 where id = (select lid from fixture);
do $test$
declare f fixture;
begin
  select * into strict f from fixture;
  perform api.switch_demo(f.sid,f.holder);
  if api.approve_proposal(f.sid,f.holder,f.pid,1,gen_random_uuid())->>'code' is distinct from 'STALE_VERSION'
    then raise exception 'Stale approval accepted'; end if;
  if api.request_offer(f.sid,f.holder,f.lid,2,gen_random_uuid())->>'code' is distinct from 'INELIGIBLE'
    then raise exception 'Self request accepted'; end if;
  perform api.switch_demo(f.sid,f.seeker);
end
$test$;
select ok(exists (select from private.proposals where id=(select pid from fixture)
  and state='closed' and reason='changed'), 'New price requires new consent');
update fixture set pid = (api.request_offer(sid,seeker,lid,2,gen_random_uuid())->>'proposal_id')::uuid;
do $test$ begin perform api.switch_demo(sid,holder) from fixture; end $test$;

-- A failed event write occurs AFTER the reservation and allocation were inserted.
create function pg_temp.refuse_approval() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.action = 'approved' and exists (select from private.allocations where scope_id=new.scope_id)
    then raise exception 'Injected event failure' using errcode='P0471'; end if;
  return new;
end
$$;
create trigger fail_one_event before insert on private.events
  for each row execute function pg_temp.refuse_approval();
do $test$
begin
  begin
    perform api.approve_proposal(sid,holder,pid,1,approval_key) from fixture;
    raise exception 'The test did not inject a failure';
  exception when sqlstate 'P0471' then null; end;
end
$test$;
drop trigger fail_one_event on private.events;
select ok(not exists (select from private.reservations where scope_id=(select sid from fixture))
  and not exists (select from private.allocations where scope_id=(select sid from fixture))
  and not exists (select from private.receipts where command_key=(select approval_key from fixture))
  and exists (select from private.listings where id=(select lid from fixture) and state='active')
  and exists (select from private.proposals where id=(select pid from fixture) and state='pending'),
  'Unexpected failure rolls back the receipt and every transition');

update fixture set rid = (api.approve_proposal(sid,holder,pid,1,approval_key)->>'reservation_id')::uuid;
set constraints all immediate;
set constraints all deferred;
select ok((select rid is not null from fixture), 'Same command key succeeds after rollback');

do $test$
declare f fixture;
begin
  select * into strict f from fixture;
  begin
    delete from private.allocations where reservation_id = f.rid;
    set constraints all immediate;
    raise exception 'Allowed missing allocation';
  exception when foreign_key_violation then null; end;
  begin
    update private.allocations set released_at=clock_timestamp() where reservation_id = f.rid;
    set constraints all immediate;
    raise exception 'Allowed early release';
  exception when foreign_key_violation then null; end;
end
$test$;
select pass('Missing or early-released allocation fails the deferred commit check');

do $test$
begin
  begin
    update private.reservations set status='completed',version=2,ended_at=expires_at
      where id=(select rid from fixture);
    raise exception 'Completion at the exact deadline was accepted';
  exception when check_violation then null; end;
end
$test$;
select pass('Exact deadline is exclusive even on direct database writes');

do $test$
declare f fixture;
begin
  select * into strict f from fixture;
  if api.cancel_reservation(f.sid,f.holder,f.rid,1,gen_random_uuid())->>'status' is distinct from 'cancelled'
    then raise exception 'Cancellation failed'; end if;
  perform api.switch_demo(f.sid,f.seeker);
end
$test$;
set constraints all immediate;
set constraints all deferred;
select ok(exists (select from private.listings where id=(select lid from fixture) and state='active' and version=4)
  and exists (select from private.allocations where reservation_id=(select rid from fixture) and released_at is not null),
  'Cancellation reopens an eligible listing and releases only its hold');

-- Age a test hold without altering the real clock or exposing a time argument.
do $test$
declare f fixture; next_offer jsonb;
begin
  select * into strict f from fixture;
  f.pid := (api.request_offer(f.sid,f.seeker,f.lid,4,gen_random_uuid())->>'proposal_id')::uuid;
  perform api.switch_demo(f.sid,f.holder);
  f.rid := (api.approve_proposal(f.sid,f.holder,f.pid,1,gen_random_uuid())->>'reservation_id')::uuid;
  update private.reservations set approved_at=now()-interval '6 minutes', expires_at=now()-interval '1 minute'
    where id=f.rid;
  perform api.switch_demo(f.sid,f.seeker);
  if api.reservation_status(f.sid,f.seeker,f.rid)->>'status' is distinct from 'expired'
    then raise exception 'Exposed a stale hold'; end if;
  next_offer := api.demo_offer(f.sid,f.seeker);
  if next_offer->>'status' is distinct from 'active' or
    api.request_offer(f.sid,f.seeker,f.lid,(next_offer->>'version')::int,gen_random_uuid())->>'status'
      is distinct from 'pending' then raise exception 'Eligible listing stayed blocked'; end if;
  if api.confirm_reservation(f.sid,f.seeker,f.rid,1,gen_random_uuid())->>'code' is distinct from 'HOLD_EXPIRED'
    then raise exception 'Late confirmation accepted'; end if;
end
$test$;
set constraints all immediate;
select ok(not exists (select from private.allocations where scope_id=(select sid from fixture) and released_at is null)
  and (select count(*)=1 from private.events where scope_id=(select sid from fixture) and action='expired'),
  'Read projection and fresh request reconcile expiry without a cleanup job');
select * from finish();
rollback;
