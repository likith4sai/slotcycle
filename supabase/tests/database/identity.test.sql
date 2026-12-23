begin;
select plan(21);
select ok(not has_function_privilege('anon','api.open_session()','execute'), 'Unauthenticated RPC denied');
select ok(not has_table_privilege('authenticated','private.actors','SELECT'), 'No client table reads');
select ok(not has_table_privilege('authenticated','private.scopes','UPDATE'), 'No client scope updates');
select ok((select bool_and(relrowsecurity and relforcerowsecurity) from pg_class
  where oid in ('private.actors'::regclass,'private.scopes'::regclass)), 'Forced RLS');
select ok((select not (rolsuper or rolcanlogin or rolbypassrls) from pg_roles
  where rolname='slotcycle_identity'), 'Definer is restricted');

-- Disposable auth principals exist only in this rolled-back transaction.
insert into auth.users(id,is_anonymous) values
 ('00000000-0000-4000-8000-000000000001',true),
 ('00000000-0000-4000-8000-000000000002',true),
 ('00000000-0000-4000-8000-000000000003',false);
insert into auth.sessions(id,user_id,created_at,updated_at) values
 ('10000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000001',now(),now()),
 ('10000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-000000000002',now(),now()),
 ('10000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-000000000003',now(),now());
set local role authenticated;
do $test$
declare
  a jsonb;
  b jsonb;
  fresh jsonb;
  first_uid text := '00000000-0000-4000-8000-000000000001';
  claim jsonb := jsonb_build_object('role','authenticated','is_anonymous',true,'sub',first_uid,'session_id','10000000-0000-4000-8000-000000000001');
begin
  perform set_config('request.jwt.claims',claim::text,true);
  a := api.open_session();
  if a->>'active' is distinct from 'seeker' or a->'actors' is distinct from api.open_session()->'actors'
    then raise exception 'unstable bootstrap'; end if;
  perform set_config('request.jwt.claims',(claim || '{"session_id":"10000000-0000-4000-8000-000000000002","sub":"00000000-0000-4000-8000-000000000002"}')::text,true);
  b := api.open_session();
  if b->>'scope' is not distinct from a->>'scope' then raise exception 'shared guest scope'; end if;
  begin
    perform api.switch_demo((b->>'scope')::uuid,(a#>>'{actors,holder}')::uuid);
    raise exception 'foreign actor accepted';
  exception when insufficient_privilege then null; end;
  begin
    perform api.reset_demo((a->>'scope')::uuid);
    raise exception 'foreign reset accepted';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claims',claim::text,true);
  if api.switch_demo((a->>'scope')::uuid,(a#>>'{actors,holder}')::uuid)->>'active'
      is distinct from 'holder' then raise exception 'authorized switch failed'; end if;
  fresh := api.reset_demo((a->>'scope')::uuid);
  if fresh->>'scope' is not distinct from a->>'scope' or fresh->>'active' is distinct from 'seeker'
    then raise exception 'reset failed'; end if;
  begin
    perform api.reset_demo((a->>'scope')::uuid);
    raise exception 'stale generation accepted';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claims',(claim || '{"session_id":"10000000-0000-4000-8000-000000000002","sub":"00000000-0000-4000-8000-000000000002"}')::text,true);
  if api.open_session()->'actors' is distinct from b->'actors' then raise exception 'unrelated scope changed'; end if;
end
$test$;
reset role;
select pass('Independent demos, actor isolation, allowed switch, reset and stale generation');

set local role authenticated;
do $test$
declare
  member jsonb;
  claim jsonb := '{"role":"authenticated","sub":"00000000-0000-4000-8000-000000000003","session_id":"10000000-0000-4000-8000-000000000003","is_anonymous":false,"app_metadata":{"provider":"google"}}';
begin
  perform set_config('request.jwt.claims',claim::text,true);
  member := api.open_session();
  if member->>'kind' is distinct from 'shared' or member->>'active' is distinct from 'member'
    or member->'actors' is distinct from api.open_session()->'actors'
    then raise exception 'member bootstrap failed'; end if;
  begin
    perform api.reset_demo((member->>'scope')::uuid);
    raise exception 'member reset allowed';
  exception when insufficient_privilege then null; end;
  begin
    perform api.switch_demo((member->>'scope')::uuid,(member#>>'{actors,member}')::uuid);
    raise exception 'member switch allowed';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claims',(claim - 'is_anonymous')::text,true);
  begin
    perform api.open_session();
    raise exception 'missing anonymous flag accepted';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claims',((claim - 'app_metadata') || '{"user_metadata":{"provider":"google"}}')::text,true);
  begin
    perform api.open_session();
    raise exception 'user metadata trusted';
  exception when insufficient_privilege then null; end;
end
$test$;
reset role;
select pass('Google membership, member restrictions and fail-closed claims');

-- Exercise policy visibility independently of the function-level predicates.
set local role slotcycle_identity;
do $test$
begin
  perform set_config('request.jwt.claims','{"role":"authenticated","sub":"00000000-0000-4000-8000-000000000001","session_id":"10000000-0000-4000-8000-000000000001","is_anonymous":true}',true);
  if (select count(*) from private.scopes) <> 1 or (select count(*) from private.actors) <> 2
    then raise exception 'unexpected RLS visibility'; end if;
  update private.scopes set active_persona = 'holder'
    where guest_uid <> '00000000-0000-4000-8000-000000000001'::uuid;
  if found then raise exception 'foreign mutation visible'; end if;
  begin
    insert into private.scopes(kind,guest_uid,active_persona,idle_until)
      values ('demo','00000000-0000-4000-8000-000000000003','seeker',now()+interval '1 hour');
    raise exception 'foreign demo created';
  exception when insufficient_privilege then null; end;
  update private.scopes set idle_until = clock_timestamp() - interval '1 minute';
  if exists (select 1 from private.actors) then raise exception 'expired actors still visible'; end if;
end
$test$;
reset role;
select pass('Worker RLS isolates reads and writes and hides expired actors');
set local role authenticated;
do $test$
begin
  begin
    perform api.open_session();
    raise exception 'expired scope reopened';
  exception when insufficient_privilege then
    if sqlerrm <> 'Demo expired' then raise; end if;
  end;
end
$test$;
reset role;
select pass('Expired guest rejected');
select ok(not has_schema_privilege('authenticated','sc_internal','create'), 'No creation in implementation schema');
select ok(not has_table_privilege('authenticated','private.current_subject','SELECT'), 'Client cannot read session gate');
select ok(not has_function_privilege('authenticated','sc_internal.caller_id()','EXECUTE'), 'No helper access');
select ok(not has_function_privilege('anon','api.reset_demo(uuid)','EXECUTE')
  and not has_function_privilege('anon','api.switch_demo(uuid,uuid)','EXECUTE'), 'No anonymous mutations');

set local role authenticated;
do $test$
declare
  base jsonb := '{"role":"authenticated","sub":"00000000-0000-4000-8000-000000000002","is_anonymous":true}';
  variant jsonb;
begin
  foreach variant in array array[
    base,
    base || '{"session_id":"10000000-0000-4000-8000-000000000003"}'::jsonb,
    base || '{"session_id":"10000000-0000-4000-8000-000000000002","is_anonymous":false,"app_metadata":{"provider":"google"}}'::jsonb
  ] loop
    perform set_config('request.jwt.claims',variant::text,true);
    begin
      perform api.open_session();
      raise exception 'invalid session binding accepted';
    exception when insufficient_privilege then null; end;
  end loop;
end
$test$;
reset role;
select pass('Missing, foreign and wrong-account-type session claims rejected');
-- Even the restricted worker cannot read whole Auth tables or create objects.
select ok(not has_table_privilege('slotcycle_identity','auth.users','SELECT')
  and not has_table_privilege('slotcycle_identity','auth.sessions','SELECT'),
  'No direct worker access to Auth records');
select ok(not has_schema_privilege('slotcycle_identity','sc_internal','CREATE')
  and not has_schema_privilege('slotcycle_identity','private','CREATE')
  and not pg_has_role('authenticated','slotcycle_identity','MEMBER'),
  'Clients cannot become the worker and the worker cannot create objects');

-- Confirm the same verified subject disappears immediately as each server-side
-- condition changes. All changes use the rollback-only second guest fixture.
set local request.jwt.claims = '{"role":"authenticated","sub":"00000000-0000-4000-8000-000000000002","session_id":"10000000-0000-4000-8000-000000000002","is_anonymous":true}';
select is(sc_internal.caller_id(), '00000000-0000-4000-8000-000000000002'::uuid, 'Active session resolves the correct guest');
update auth.sessions set not_after = statement_timestamp() where id = '10000000-0000-4000-8000-000000000002';
select ok(sc_internal.caller_id() is null, 'Expired Auth session is rejected');
update auth.sessions set not_after = null where id = '10000000-0000-4000-8000-000000000002';
update auth.users set banned_until = now()+interval '1 day' where id = '00000000-0000-4000-8000-000000000002';
select ok(sc_internal.caller_id() is null, 'Suspended account is rejected');
update auth.users set banned_until = null, deleted_at = now() where id = '00000000-0000-4000-8000-000000000002';
select ok(sc_internal.caller_id() is null, 'Soft-deleted account is rejected');
update auth.users set deleted_at = null where id = '00000000-0000-4000-8000-000000000002';
select is(sc_internal.caller_id(), '00000000-0000-4000-8000-000000000002'::uuid, 'Active account resolves again after restoring eligibility');
select * from finish();
rollback;
