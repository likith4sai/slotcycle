-- The view owner can read Auth metadata. The identity role can see only its
-- current subject or no rows, never a list of sessions, emails or credentials.
create view private.current_subject with (security_barrier = true) as
select s.user_id
from auth.sessions s
join auth.users u on u.id = s.user_id
where s.id = nullif(sc_internal.claims()->>'session_id', '')::uuid
  and s.user_id = nullif(sc_internal.claims()->>'sub', '')::uuid
  and sc_internal.claims()->>'role' = 'authenticated'
  and to_jsonb(u.is_anonymous) = sc_internal.claims()->'is_anonymous'
  and (s.not_after is null or s.not_after > statement_timestamp())
  and u.deleted_at is null
  and (u.banned_until is null or u.banned_until <= statement_timestamp());

revoke all on private.current_subject from public, anon, authenticated;
grant select on private.current_subject to slotcycle_identity;

-- Keep all entry points and existing actor policies on one fail-closed check.
create or replace function sc_internal.caller_id() returns uuid
language sql stable security invoker set search_path = ''
as $$ select user_id from private.current_subject $$;
revoke all on function sc_internal.caller_id() from public, anon, authenticated;
grant execute on function sc_internal.caller_id() to slotcycle_identity;

alter policy read_shared_scope on private.scopes
  using (kind = 'shared' and (select sc_internal.caller_id()) is not null
    and sc_internal.claims()->'is_anonymous' = 'false'::jsonb
    and sc_internal.claims() #>> '{app_metadata,provider}' = 'google');
