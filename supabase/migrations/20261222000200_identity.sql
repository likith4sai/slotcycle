-- Identity is derived from GoTrue's signed claims. Keep data out of the Data API.
create role slotcycle_identity nologin noinherit nobypassrls;
grant slotcycle_identity to postgres;
create schema sc_internal;
revoke all on schema sc_internal from public, anon, authenticated;
grant usage on schema sc_internal to authenticated, slotcycle_identity;
grant usage on schema private to slotcycle_identity;

-- PostgREST sets these transaction-local claims after verifying the bearer token.
-- The worker needs no access to the managed auth schema or its tables.
create function sc_internal.claims() returns jsonb
language sql stable security invoker set search_path = ''
as $$ select nullif(current_setting('request.jwt.claims', true), '')::jsonb $$;
create function sc_internal.caller_id() returns uuid
language sql stable security invoker set search_path = ''
as $$ select nullif(sc_internal.claims()->>'sub', '')::uuid $$;
revoke all on function sc_internal.claims(), sc_internal.caller_id() from public, anon, authenticated;
grant execute on function sc_internal.claims(), sc_internal.caller_id() to slotcycle_identity;

create table private.scopes (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('demo','shared')),
  guest_uid uuid unique references auth.users(id) on delete cascade,
  active_persona text,
  idle_until timestamptz,
  unique (id, kind),
  check (
    (kind = 'shared' and guest_uid is null and active_persona is null and idle_until is null)
    or (kind = 'demo' and guest_uid is not null and idle_until is not null
      and active_persona is not null and active_persona in ('seeker','holder'))
  )
);
create unique index single_shared_scope on private.scopes (kind) where kind = 'shared';
create index demo_expiry on private.scopes (idle_until) where kind = 'demo';
insert into private.scopes(kind) values ('shared');

create table private.actors (
  id uuid primary key default gen_random_uuid(),
  scope_id uuid not null,
  kind text not null,
  uid uuid not null references auth.users(id) on delete cascade,
  persona text not null,
  unique (scope_id, id),
  unique (scope_id, uid, persona),
  foreign key (scope_id, kind) references private.scopes(id, kind) on delete cascade,
  check ((kind = 'demo' and persona in ('holder','seeker'))
      or (kind = 'shared' and persona = 'member'))
);
create unique index single_demo_persona on private.actors(scope_id, persona) where kind = 'demo';
create unique index single_shared_member on private.actors(uid) where kind = 'shared';

revoke all on private.scopes, private.actors from public, anon, authenticated;
alter table private.scopes enable row level security;
alter table private.actors enable row level security;
alter table private.scopes force row level security;
alter table private.actors force row level security;
grant select, insert, delete on private.scopes to slotcycle_identity;
grant update (active_persona, idle_until) on private.scopes to slotcycle_identity;
grant select, insert on private.actors to slotcycle_identity;

create policy own_demo_scope on private.scopes for all to slotcycle_identity
  using (kind = 'demo' and guest_uid = sc_internal.caller_id() and sc_internal.claims()->'is_anonymous' = 'true'::jsonb)
  with check (kind = 'demo' and guest_uid = sc_internal.caller_id() and sc_internal.claims()->'is_anonymous' = 'true'::jsonb);
create policy read_shared_scope on private.scopes for select to slotcycle_identity
  using (kind = 'shared' and sc_internal.claims()->'is_anonymous' = 'false'::jsonb
    and sc_internal.claims() #>> '{app_metadata,provider}' = 'google');
create policy own_actor on private.actors for all to slotcycle_identity
  using (uid = sc_internal.caller_id() and exists (
    select 1 from private.scopes s where s.id = scope_id and
      (s.kind = 'shared' or (s.guest_uid = sc_internal.caller_id() and s.idle_until > clock_timestamp()))
  ))
  with check (uid = sc_internal.caller_id() and exists (
    select 1 from private.scopes s where s.id = scope_id and
      (s.kind = 'shared' or (s.guest_uid = sc_internal.caller_id() and s.idle_until > clock_timestamp()))
  ));

-- Expose only the invoker wrappers below. The internal function rechecks the
-- complete authorization boundary even when invoked directly with SQL privileges.
create function sc_internal.identity_command(op text, expected_scope uuid, target_actor uuid)
returns jsonb language plpgsql volatile security definer set search_path = ''
as $$
declare
  who uuid := sc_internal.caller_id();
  claims jsonb := sc_internal.claims();
  env private.scopes%rowtype;
  selected text;
  result jsonb;
begin
  if who is null or claims->>'role' is distinct from 'authenticated'
    or jsonb_typeof(claims->'is_anonymous') is distinct from 'boolean' then
    raise exception using errcode = '42501', message = 'Identity unavailable';
  end if;
  if op is null or op not in ('open','switch','reset')
    or (op = 'open') <> (expected_scope is null)
    or (op = 'switch') <> (target_actor is not null) then
    raise exception using errcode = '22023', message = 'Invalid operation';
  end if;
  if claims->'is_anonymous' = 'true'::jsonb then
    if op = 'open' then
      insert into private.scopes(kind, guest_uid, active_persona, idle_until)
        values ('demo',who,'seeker',clock_timestamp() + interval '24 hours')
        on conflict (guest_uid) do nothing;
    end if;
    select s.* into env from private.scopes s
      where s.guest_uid = who and s.kind = 'demo' for update;
    if not found or (op <> 'open' and expected_scope is distinct from env.id) then
      raise exception using errcode = '42501', message = 'Demo unavailable';
    end if;
    if env.idle_until <= clock_timestamp() then
      raise exception using errcode = '42501', message = 'Demo expired';
    end if;
    if op = 'reset' then
      -- A new scope ID is the generation token. Old mutations cannot target it.
      delete from private.scopes where id = env.id;
      insert into private.scopes(kind, guest_uid, active_persona, idle_until)
        values ('demo',who,'seeker',clock_timestamp() + interval '24 hours')
        returning * into env;
    elsif op = 'switch' then
      select a.persona into selected from private.actors a
        where a.scope_id = env.id and a.uid = who and a.id = target_actor and a.kind = 'demo';
      if not found then
        raise exception using errcode = '42501', message = 'Demo unavailable';
      end if;
      env.active_persona := selected;
    end if;
    update private.scopes set idle_until = clock_timestamp() + interval '24 hours',
      active_persona = env.active_persona where id = env.id returning * into env;
    insert into private.actors(scope_id,kind,uid,persona)
      values (env.id,'demo',who,'seeker'), (env.id,'demo',who,'holder')
      on conflict (scope_id,uid,persona) do nothing;
    selected := env.active_persona;
  else
    if op <> 'open' or claims #>> '{app_metadata,provider}' is distinct from 'google' then
      raise exception using errcode = '42501', message = 'Identity unavailable';
    end if;
    select s.* into strict env from private.scopes s where s.kind = 'shared';
    insert into private.actors(scope_id,kind,uid,persona)
      values (env.id,'shared',who,'member') on conflict (scope_id,uid,persona) do nothing;
    selected := 'member';
  end if;
  select jsonb_build_object('scope',env.id,'kind',env.kind,'active',selected,
    'actors',jsonb_object_agg(a.persona,a.id),'idle_until',env.idle_until)
    into result from private.actors a where a.scope_id = env.id and a.uid = who;
  if result->'actors'->>selected is null then
    raise exception using errcode = '42501', message = 'Identity unavailable';
  end if;
  return result;
end;
$$;

grant create on schema sc_internal to slotcycle_identity;
alter function sc_internal.identity_command(text,uuid,uuid) owner to slotcycle_identity;
revoke create on schema sc_internal from slotcycle_identity;
revoke all on function sc_internal.identity_command(text,uuid,uuid) from public, anon, authenticated;
grant execute on function sc_internal.identity_command(text,uuid,uuid) to authenticated;

create function api.open_session() returns jsonb
language sql volatile security invoker set search_path = ''
as $$ select sc_internal.identity_command('open',null,null) $$;
create function api.switch_demo(expected_scope uuid, target_actor uuid) returns jsonb
language sql volatile security invoker set search_path = ''
as $$ select sc_internal.identity_command('switch',expected_scope,target_actor) $$;
create function api.reset_demo(expected_scope uuid) returns jsonb
language sql volatile security invoker set search_path = ''
as $$ select sc_internal.identity_command('reset',expected_scope,null) $$;
revoke all on function api.open_session(), api.switch_demo(uuid,uuid), api.reset_demo(uuid)
  from public, anon, authenticated;
grant execute on function api.open_session(), api.switch_demo(uuid,uuid), api.reset_demo(uuid)
  to authenticated;
