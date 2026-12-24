begin;
select plan(5);
select ok(not has_function_privilege('anon','api.decline_request(uuid,uuid,uuid,integer,uuid)','execute')
 and not has_function_privilege('anon','api.withdraw_request(uuid,uuid,uuid,integer,uuid)','execute')
 and not has_function_privilege('authenticated','sc_internal.close_sale_request(text,uuid,uuid,uuid,integer)','execute'),
 'Only authenticated users may use request actions through the guarded API');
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


update fixture set pid=(api.request_offer(sid,seeker,lid,1,gen_random_uuid())->>'proposal_id')::uuid;
select is((select api.decline_request(sid,seeker,pid,1,gen_random_uuid())->>'code' from fixture),
 'NO_LONGER_AVAILABLE','Requester cannot decline as owner');
select is((select api.withdraw_request(sid,seeker,pid,2,gen_random_uuid())->>'code' from fixture),
 'STALE_VERSION','Stale version rejected');
do $test$
declare f fixture; res jsonb; new_id uuid;
begin
 select * into strict f from fixture;
 res:=api.withdraw_request(f.sid,f.seeker,f.pid,1,f.approval_key);
 if res->>'status' is distinct from 'withdrawn' or res is distinct from
   api.withdraw_request(f.sid,f.seeker,f.pid,1,f.approval_key) then raise exception 'Withdrawal replay failed'; end if;
 new_id:=(api.request_offer(f.sid,f.seeker,f.lid,1,gen_random_uuid())->>'proposal_id')::uuid;
 if new_id is null or new_id=f.pid then raise exception 'Fresh request blocked'; end if;
 perform api.switch_demo(f.sid,f.holder);
 if api.withdraw_request(f.sid,f.holder,new_id,1,gen_random_uuid())->>'code' is distinct from 'NO_LONGER_AVAILABLE'
 then raise exception 'Owner impersonated requester'; end if;
 if api.decline_request(f.sid,f.holder,new_id,1,gen_random_uuid())->>'status' is distinct from 'declined'
 then raise exception 'Decline failed'; end if;
 if api.approve_proposal(f.sid,f.holder,new_id,2,gen_random_uuid())->>'ok' is distinct from 'false'
 then raise exception 'Closed request approved'; end if;
 if not exists(select from jsonb_array_elements(api.marketplace(f.sid,f.holder)->'activity') x
    where x->>'id'=new_id::text and x#>>'{timeline,1,action}'='declined')
 then raise exception 'Missing event history'; end if;
end
$test$;
select ok((select count(*)=2 from private.events where action in ('withdrawn','declined') and scope_id=(select sid from fixture)),
 'Exactly one event per close');
select ok((select state='active' and version=1 from private.listings where id=(select lid from fixture))
 and not exists(select from private.reservations where scope_id=(select sid from fixture)),
 'Listing remains open with no hold');
select * from finish();
rollback;
