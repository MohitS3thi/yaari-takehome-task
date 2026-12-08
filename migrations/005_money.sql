-- 005_money.sql
-- record_payment_held, approve_work, refund.
-- Every function locks the booking row first (FOR UPDATE), so all money movement
-- on one booking happens one at a time. Ledger signs: + means the account gains.
--
--   payment held X        customer -X, escrow +X
--   approve (held H)      escrow -H, pro +(H - C), yaari +C     C = floor(H * bps / 10000)
--   refund R              escrow -R, customer +R                (only while held)

-- Stripe webhook. Idempotent: the event id is the inbox primary key.
-- Returns 'processed', 'duplicate', 'ignored' or 'rejected'.
create function record_payment_held(p_booking_id uuid, p_amount_pence bigint, p_stripe_event_id text)
returns text
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_booking bookings;
  v_status  text := 'processed';
  v_note    text;
  v_txn_id  bigint;
begin
  select * into v_booking from bookings where id = p_booking_id for update;
  if not found then
    -- Raise, so nothing is stored and Stripe retries later.
    raise exception 'booking % not found for event %', p_booking_id, p_stripe_event_id;
  end if;

  if v_booking.status <> 'awaiting_payment' then
    -- A different event for a booking already paid (or a late event after release/refund).
    v_status := 'ignored';
    v_note := format('booking is already %s', v_booking.status);
  elsif p_amount_pence is distinct from v_booking.price_pence then
    -- Permanent problem: store it for a human instead of raising (Stripe would retry forever).
    v_status := 'rejected';
    v_note := format('amount %s does not match price %s', p_amount_pence, v_booking.price_pence);
  end if;

  insert into webhook_inbox (stripe_event_id, booking_id, amount_pence, status, note)
  values (p_stripe_event_id, p_booking_id, p_amount_pence, v_status, v_note)
  on conflict (stripe_event_id) do nothing;
  if not found then
    return 'duplicate';   -- seen this event before: no money moves
  end if;

  if v_status = 'processed' then
    insert into ledger_txns (booking_id, kind) values (p_booking_id, 'payment')
    returning id into v_txn_id;
    perform ledger_line(v_txn_id, 'customer', -p_amount_pence, p_customer_id => v_booking.customer_id);
    perform ledger_line(v_txn_id, 'escrow', p_amount_pence);
    update bookings set status = 'held' where id = p_booking_id;
  end if;
  return v_status;
end $$;

-- Customer approves the work: release what is held in escrow to the Pro and Yaari.
create function approve_work(p_booking_id uuid)
returns bigint
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_booking bookings;
  v_held    bigint;
  v_yaari   bigint;
  v_txn_id  bigint;
begin
  select * into v_booking from bookings where id = p_booking_id for update;
  if not found then
    raise exception 'booking % not found', p_booking_id;
  end if;
  if v_booking.status <> 'held' then
    raise exception 'booking % is %: only a held booking can be approved', p_booking_id, v_booking.status;
  end if;

  -- Release what is actually held (price minus any refunds so far), not the price.
  v_held := booking_balance(p_booking_id, 'escrow');
  -- Integer division rounds down, so any odd penny goes to the Pro.
  v_yaari := v_held * v_booking.commission_bps / 10000;

  insert into ledger_txns (booking_id, kind) values (p_booking_id, 'release')
  returning id into v_txn_id;
  perform ledger_line(v_txn_id, 'escrow', -v_held);
  perform ledger_line(v_txn_id, 'pro', v_held - v_yaari, p_pro_id => v_booking.pro_id);
  perform ledger_line(v_txn_id, 'yaari', v_yaari);

  update bookings set status = 'released', released_at = app_now() where id = p_booking_id;
  return v_txn_id;
end $$;

-- Partial refunds allowed while the money is still held; never more than is held.
-- Escrow holds (paid - refunded so far), so this also means: never more than was paid.
-- Rule after release: refund() refuses. Once the Pro has been paid, taking money back
-- is a dispute (a human decides who pays it back), not an automatic refund.
create function refund(p_booking_id uuid, p_amount_pence bigint)
returns bigint
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_booking bookings;
  v_held    bigint;
  v_txn_id  bigint;
begin
  if p_amount_pence is null or p_amount_pence <= 0 then
    raise exception 'refund amount must be positive';
  end if;

  select * into v_booking from bookings where id = p_booking_id for update;
  if not found then
    raise exception 'booking % not found', p_booking_id;
  end if;
  if v_booking.status <> 'held' then
    raise exception 'booking % is %: only a held booking can be refunded (after release, open a dispute)',
      p_booking_id, v_booking.status;
  end if;

  v_held := booking_balance(p_booking_id, 'escrow');
  if p_amount_pence > v_held then
    raise exception 'refund of % exceeds the % still held for booking %', p_amount_pence, v_held, p_booking_id;
  end if;

  insert into ledger_txns (booking_id, kind) values (p_booking_id, 'refund')
  returning id into v_txn_id;
  perform ledger_line(v_txn_id, 'escrow', -p_amount_pence);
  perform ledger_line(v_txn_id, 'customer', p_amount_pence, p_customer_id => v_booking.customer_id);

  if p_amount_pence = v_held then
    update bookings set status = 'refunded' where id = p_booking_id;
  end if;
  return v_txn_id;
end $$;
