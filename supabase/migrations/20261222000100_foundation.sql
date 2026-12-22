-- Local Supabase baseline. No client tables, business functions or user data.
create schema if not exists api;
create schema if not exists private;

revoke all on schema private from public, anon, authenticated;
revoke all on schema api from public, anon, authenticated;
grant usage on schema api to authenticated;

-- Global default applies only to future functions created by this migration role.
-- Future migrations must explicitly grant EXECUTE per signature.
alter default privileges revoke execute on functions from public, anon, authenticated;
alter default privileges in schema api, private
  revoke execute on functions from public, anon, authenticated;
alter default privileges in schema api, private
  revoke all on tables from public, anon, authenticated;
alter default privileges in schema api, private
  revoke all on sequences from public, anon, authenticated;
