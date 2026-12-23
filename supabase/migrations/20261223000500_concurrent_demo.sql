-- The deterministic legacy fixture matches two different unique indexes.
-- Concurrent first visits must tolerate a conflict on either one. The strict
-- read below still requires the expected scope, owner and booking to exist.
create or replace function sc_internal.offer_view(sid uuid, actor uuid, rid uuid) returns jsonb
language plpgsql volatile security invoker set search_path = '' as $$
declare
  l private.listings;
  b private.bookings;
  h private.reservations;
  holder uuid;
  ts timestamptz;
begin
  if rid is not null then
    select r.* into h from private.reservations r join private.proposals p
      on p.scope_id = r.scope_id and p.id = r.proposal_id
      where r.scope_id = sid and r.id = rid and actor in (p.requester_id,p.recipient_id);
    if not found then return '{"ok":false,"code":"NO_LONGER_AVAILABLE"}'; end if;
    ts := clock_timestamp();
    return jsonb_build_object('ok',true,'reservation_id',h.id,'version',h.version,
      'status',case when h.status = 'held' and ts >= h.expires_at then 'expired' else h.status end,
      'expires_at',h.expires_at,'server_time',ts);
  end if;

  -- One deterministic fixture key per private demo. An existing demo never
  -- gets a new offer merely because its first offer was completed or expired.
  select id into holder from private.actors where scope_id = sid and kind = 'demo' and persona = 'holder';
  if not found then raise exception 'Demo unavailable' using errcode = '42501'; end if;
  insert into private.bookings(scope_id,id,owner_id,starts_at,seat_count,face_value_paise)
    values (sid,sid,holder,clock_timestamp()+interval '2 hours',2,50000)
    on conflict do nothing;
  if found then
    insert into private.listings(scope_id,booking_id,owner_id,face_value_paise,total_paise)
      values (sid,sid,holder,50000,45000);
  end if;
  select * into strict b from private.bookings where scope_id = sid and id = sid and owner_id = holder for share;
  select * into strict l from private.listings where scope_id = sid and booking_id = b.id;
  select * into h from private.reservations where scope_id = sid and listing_id = l.id and status = 'held';
  ts := clock_timestamp();
  return jsonb_build_object('ok',true,'listing_id',l.id,'version',case
      when l.state = 'held' and ts >= h.expires_at then l.version+1 else l.version end,'total_paise',l.total_paise,
    'seat_count',b.seat_count,'starts_at',b.starts_at,'server_time',ts,'status',case
      when l.state = 'completed' then 'completed'
      when ts >= b.starts_at - interval '15 minutes' then 'expired'
      when l.state = 'held' and ts >= h.expires_at then 'active' else l.state end);
end
$$;
