-- Phase 4A. One immutable synthetic seat bundle per offer. No split or swap legs.
create role slotcycle_reservation nologin noinherit nobypassrls;
grant slotcycle_reservation to postgres;
grant usage on schema private, sc_internal to slotcycle_reservation;
grant execute on function sc_internal.claims(), sc_internal.caller_id() to slotcycle_reservation;
grant select on private.current_subject, private.scopes, private.actors to slotcycle_reservation;
-- PostgreSQL requires an UPDATE privilege to lock a demo row FOR SHARE.
grant update (idle_until) on private.scopes to slotcycle_reservation;
alter policy own_demo_scope on private.scopes to slotcycle_identity, slotcycle_reservation;
alter policy read_shared_scope on private.scopes to slotcycle_identity, slotcycle_reservation;
alter policy own_actor on private.actors to slotcycle_identity, slotcycle_reservation;

-- Existing identity policies restrict this query to one visible scope or none.
create function sc_internal.reservation_scope() returns uuid
language sql stable security invoker set search_path = ''
as $$
  select s.id from private.scopes s
  where s.kind = 'shared' or s.idle_until > clock_timestamp()
$$;
revoke all on function sc_internal.reservation_scope() from public, anon, authenticated;
grant execute on function sc_internal.reservation_scope() to slotcycle_reservation;

-- Eligibility projection only. The worker cannot query credentials or Auth tables.
create view private.eligible_actors with (security_barrier = true) as
select a.scope_id, a.id from private.actors a join auth.users u on u.id = a.uid
where u.deleted_at is null and (u.banned_until is null or u.banned_until <= statement_timestamp())
  and u.is_anonymous = (a.kind = 'demo');
revoke all on private.eligible_actors from public, anon, authenticated;
grant select on private.eligible_actors to slotcycle_reservation;

create table private.bookings (
  scope_id uuid not null references private.scopes on delete cascade,
  id uuid not null default gen_random_uuid(),
  owner_id uuid not null,
  starts_at timestamptz not null check (isfinite(starts_at)),
  seat_count smallint not null check (seat_count > 0),
  face_value_paise integer not null check (face_value_paise > 0),
  primary key (scope_id,id),
  unique (scope_id,id,owner_id,face_value_paise),
  foreign key (scope_id,owner_id) references private.actors(scope_id,id)
);

create table private.listings (
  scope_id uuid not null references private.scopes on delete cascade,
  id uuid not null default gen_random_uuid(),
  booking_id uuid not null,
  owner_id uuid not null,
  face_value_paise integer not null,
  total_paise integer not null check (total_paise between 1 and face_value_paise),
  state text not null default 'active' check (state in ('active','held','completed','expired','withdrawn')),
  version integer not null default 1 check (version > 0),
  primary key (scope_id,id),
  unique (scope_id,id,booking_id),
  unique (scope_id,id,owner_id),
  foreign key (scope_id,booking_id,owner_id,face_value_paise)
    references private.bookings(scope_id,id,owner_id,face_value_paise)
);
create unique index listing_live_booking on private.listings(scope_id,booking_id)
  where state in ('active','held','completed');

create table private.proposals (
  scope_id uuid not null references private.scopes on delete cascade,
  id uuid not null default gen_random_uuid(),
  target_id uuid not null,
  recipient_id uuid not null,
  requester_id uuid not null check (requester_id <> recipient_id),
  listing_version integer not null check (listing_version > 0),
  quoted_paise integer not null check (quoted_paise > 0),
  version integer not null default 1 check (version > 0),
  state text not null default 'pending' check (state in ('pending','approved','completed','closed')),
  reason text check (reason in ('conflict','expired','cancelled','changed')),
  created_at timestamptz not null default clock_timestamp(),
  check ((state = 'closed') = (reason is not null)),
  primary key (scope_id,id),
  unique (scope_id,id,target_id),
  foreign key (scope_id,target_id,recipient_id) references private.listings(scope_id,id,owner_id),
  foreign key (scope_id,requester_id) references private.actors(scope_id,id)
);
create unique index proposal_open_sender on private.proposals(scope_id,target_id,requester_id)
  where state = 'pending';

create table private.reservations (
  scope_id uuid not null references private.scopes on delete cascade,
  id uuid not null default gen_random_uuid(),
  proposal_id uuid not null,
  listing_id uuid not null,
  version integer not null default 1,
  status text not null default 'held' check (status in ('held','completed','cancelled','expired')),
  approved_at timestamptz not null,
  expires_at timestamptz not null,
  ended_at timestamptz check (isfinite(ended_at)),
  release_key timestamptz generated always as
    (case when status in ('expired','cancelled') then ended_at else 'infinity'::timestamptz end) stored,
  primary key (scope_id,id),
  unique (scope_id,id,listing_id),
  unique (scope_id,proposal_id),
  foreign key (scope_id,proposal_id,listing_id) references private.proposals(scope_id,id,target_id),
  check (expires_at > approved_at and expires_at <= approved_at + interval '5 minutes'),
  check (case when status = 'held' then ended_at is null and version = 1
    else ended_at is not null and ended_at >= approved_at and version = 2
      and ((status = 'expired') = (ended_at >= expires_at)) end)
);
create index due_holds on private.reservations(expires_at,scope_id,id) where status = 'held';
create unique index held_listing on private.reservations(scope_id,listing_id) where status = 'held';

create table private.allocations (
  scope_id uuid not null references private.scopes on delete cascade,
  reservation_id uuid not null,
  listing_id uuid not null,
  booking_id uuid not null,
  released_at timestamptz check (isfinite(released_at)),
  release_key timestamptz generated always as (coalesce(released_at,'infinity'::timestamptz)) stored,
  unique (scope_id,reservation_id,release_key),
  primary key (scope_id,reservation_id),
  foreign key (scope_id,reservation_id,listing_id) references private.reservations(scope_id,id,listing_id),
  foreign key (scope_id,listing_id,booking_id) references private.listings(scope_id,id,booking_id)
);
create unique index allocation_exclusive on private.allocations(scope_id,booking_id)
  where released_at is null;

create table private.receipts (
  scope_id uuid not null references private.scopes on delete cascade,
  actor_id uuid not null,
  command_key uuid not null,
  intent jsonb not null,
  response jsonb,
  created_at timestamptz not null default clock_timestamp(),
  primary key (scope_id,actor_id,command_key),
  foreign key (scope_id,actor_id) references private.actors(scope_id,id)
);

create table private.events (
  scope_id uuid not null references private.scopes on delete cascade,
  id uuid not null default gen_random_uuid(),
  proposal_id uuid not null,
  proposal_version integer not null,
  action text not null check (action in ('requested','approved','conflict','completed','cancelled','expired','changed')),
  occurred_at timestamptz not null,
  primary key (scope_id,id),
  unique (scope_id,proposal_id,proposal_version),
  foreign key (scope_id,proposal_id) references private.proposals(scope_id,id)
);
create table private.alerts (
  scope_id uuid not null references private.scopes on delete cascade,
  event_id uuid not null,
  recipient_id uuid not null,
  primary key (scope_id,event_id,recipient_id),
  foreign key (scope_id,event_id) references private.events(scope_id,id),
  foreign key (scope_id,recipient_id) references private.actors(scope_id,id)
);

-- Grant only the worker role access. Explicit column grants keep links immutable.
do $policy$
declare t text;
begin
  foreach t in array array['bookings','listings','proposals','reservations','allocations','receipts','events','alerts'] loop
    execute format('revoke all on private.%I from public, anon, authenticated', t);
    execute format('alter table private.%I enable row level security', t);
    execute format('alter table private.%I force row level security', t);
    execute format('grant select, insert on private.%I to slotcycle_reservation', t);
    execute format('create policy reservation_tenant on private.%I to slotcycle_reservation
      using (scope_id = (select sc_internal.reservation_scope()))
      with check (scope_id = (select sc_internal.reservation_scope()))', t);
  end loop;
end
$policy$;
-- The lock-only column has a trigger to reject actual changes.
grant update (seat_count) on private.bookings to slotcycle_reservation;
grant update (state,version) on private.listings to slotcycle_reservation;
grant update (state,version,reason) on private.proposals to slotcycle_reservation;
grant update (status,version,ended_at) on private.reservations to slotcycle_reservation;
grant update (released_at) on private.allocations to slotcycle_reservation;
grant update (response) on private.receipts to slotcycle_reservation;

create function sc_internal.guard_offer_history() returns trigger
language plpgsql security invoker set search_path = '' as $$
begin
  if tg_table_name = 'bookings' then
    raise exception 'Booking fixtures are immutable' using errcode = '23514';
  elsif tg_table_name = 'reservations' then
    if old.status <> 'held' then raise exception 'Final reservation' using errcode = '23514'; end if;
  elsif tg_table_name = 'listings' then
    if old.state = 'completed' then raise exception 'Final listing' using errcode = '23514'; end if;
  end if;
  return new;
end
$$;
create trigger immutable_booking before update on private.bookings
  for each row execute function sc_internal.guard_offer_history();
create trigger final_reservation before update on private.reservations
  for each row execute function sc_internal.guard_offer_history();
create trigger final_listing before update on private.listings
  for each row execute function sc_internal.guard_offer_history();

revoke all on function sc_internal.guard_offer_history() from public, anon, authenticated;

-- Both links must exist at commit. The generated key requires the exact release
-- instant on both rows. Held and completed bookings use the unreleased sentinel.
alter table private.reservations add constraint reservation_allocation_required
  foreign key (scope_id,id,release_key)
  references private.allocations(scope_id,reservation_id,release_key)
  deferrable initially deferred;
