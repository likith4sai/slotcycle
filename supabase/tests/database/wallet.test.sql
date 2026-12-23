begin;
select plan(6);
select ok(not has_function_privilege('anon','api.marketplace(uuid,uuid)','execute')
  and not has_function_privilege('authenticated','sc_internal.seed_wallet(uuid,uuid)','execute')
  and not has_function_privilege('authenticated','sc_internal.apply_listing(text,uuid,uuid,uuid,integer,integer)','execute')
  and not has_table_privilege('authenticated','private.sample_shows','select'),
  'Visitors and authenticated clients cannot bypass the market commands');

-- Two distinct member identities. Live Google consent is outside this test.
insert into auth.users(id,is_anonymous) values
  ('00000000-0000-4000-8000-000000000010',false),('00000000-0000-4000-8000-000000000011',false);
insert into auth.sessions(id,user_id,created_at,updated_at) values
  ('10000000-0000-4000-8000-000000000010','00000000-0000-4000-8000-000000000010',now(),now()),
  ('10000000-0000-4000-8000-000000000011','00000000-0000-4000-8000-000000000011',now(),now());
set local role authenticated;
do $test$
declare
  a text := '{"role":"authenticated","sub":"00000000-0000-4000-8000-000000000010","session_id":"10000000-0000-4000-8000-000000000010","is_anonymous":false,"app_metadata":{"provider":"google"}}';
  b text := replace(a,'000010"','000011"');
  sid uuid; owner_id uuid; buyer_id uuid; bid uuid; lid uuid; pid uuid;
  ctx jsonb; book jsonb; item jsonb; result jsonb;
begin
  perform set_config('request.jwt.claims',a,true);
  ctx := api.open_session();
  sid := (ctx->>'scope')::uuid;
  owner_id := (ctx#>>'{actors,member}')::uuid;
  book := api.marketplace(sid,owner_id)#>'{wallet,0}';
  bid := (book->>'booking')::uuid;
  if bid is null or book->>'status' is distinct from 'available' then raise exception 'Missing sample wallet'; end if;
  result := api.publish_listing(sid,owner_id,bid,0,32000,gen_random_uuid());
  lid := (result->>'listing_id')::uuid;
  if lid is null then raise exception 'Missing listing'; end if;
  if exists (select from jsonb_array_elements(api.marketplace(sid,owner_id)->'offers') x
    where x->>'id'=lid::text) then raise exception 'Own listing exposed as requestable'; end if;

  perform set_config('request.jwt.claims',b,true);
  buyer_id := (api.open_session()#>>'{actors,member}')::uuid;
  begin
    perform api.marketplace(sid,owner_id);
    raise exception 'Other wallet exposed';
  exception when insufficient_privilege then null; end;
  select x into strict item from jsonb_array_elements(api.marketplace(sid,buyer_id)->'offers') x
    where x->>'id'=lid::text;
  if item ?| array['booking','owner_id','face','uid'] or item->>'totalPaise' is distinct from '32000'
    then raise exception 'Invalid public projection'; end if;
  pid := (api.request_offer(sid,buyer_id,lid,1,gen_random_uuid())->>'proposal_id')::uuid;

  perform set_config('request.jwt.claims',a,true);
  result := api.approve_proposal(sid,owner_id,pid,1,gen_random_uuid());
  if result->>'status' is distinct from 'held' then raise exception 'Approval failed'; end if;
  if api.withdraw_listing(sid,owner_id,bid,2,gen_random_uuid())->>'code' is distinct from 'NO_LONGER_AVAILABLE'
    or api.revise_listing(sid,owner_id,bid,2,100,gen_random_uuid())->>'code' is distinct from 'NO_LONGER_AVAILABLE'
    then raise exception 'Edited a held listing'; end if;
end
$test$;
reset role;
select pass('Members can request another member’s listing without access to the other wallet');
select pass('Active hold blocks price changes and withdrawal');
select is((select count(*) from private.bookings b join private.actors a on a.id=b.owner_id
  where a.uid in ('00000000-0000-4000-8000-000000000010','00000000-0000-4000-8000-000000000011')
    and b.sample_slot is not null),6::bigint,'Two stable three-booking member wallets');
select is((select count(distinct b.sample_block) from private.bookings b join private.actors a on a.id=b.owner_id
  where a.uid in ('00000000-0000-4000-8000-000000000010','00000000-0000-4000-8000-000000000011')),
  2::bigint,'Independent seat blocks for shared members');
select ok(not exists (select from private.sample_shows where cardinality(seats)<>seat_count),
  'Seat group matches the indivisible booking quantity');
select * from finish();
rollback;
