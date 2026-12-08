-- helpers.sql: included at the top of every SQL test file, inside its transaction,
-- so everything here (and everything the test does) is rolled back at the end.

\set customer_a   11111111-0000-0000-0000-000000000001
\set customer_b   11111111-0000-0000-0000-000000000002
\set pro_a 22222222-0000-0000-0000-000000000001
\set pro_b  22222222-0000-0000-0000-000000000002
\set pro_c   22222222-0000-0000-0000-000000000003

-- Let this transaction move the clock with `set local app.now = ...`.
update settings set allow_clock_override = true;

-- ok(condition, label): passes only if condition is exactly true.
create function pg_temp.ok(p_cond boolean, p_label text) returns void
language plpgsql as $$
begin
  if p_cond is distinct from true then
    raise exception 'FAIL: %', p_label;
  end if;
  raise notice 'PASS: %', p_label;
end $$;

-- throws(sql, expected error text, label): passes only if sql fails with that error.
create function pg_temp.throws(p_sql text, p_expected text, p_label text) returns void
language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    if sqlerrm ilike '%' || p_expected || '%' then
      raise notice 'PASS: %', p_label;
      return;
    end if;
    raise exception 'FAIL: % (wrong error: %)', p_label, sqlerrm;
  end;
  raise exception 'FAIL: % (no error raised)', p_label;
end $$;

-- A booking awaiting payment: job posted, one offer, tapped and accepted, all at app_now().
create function pg_temp.make_booking(p_customer uuid, p_pro uuid, p_price bigint) returns uuid
language plpgsql as $$
declare
  v_job   uuid := create_job(p_customer, 'Test job');
  v_offer uuid := submit_offer(v_job, p_pro, p_price);
begin
  return accept_offer(record_tap(v_offer, p_customer));
end $$;

-- Sum of one account's lines on one booking, optionally for one kind of txn.
create function pg_temp.lines(p_booking uuid, p_account text, p_kind text default null) returns bigint
language sql as $$
  select coalesce(sum(e.amount_pence), 0)::bigint
  from ledger_entries e join ledger_txns t on t.id = e.txn_id
  where t.booking_id = p_booking and e.account = p_account
    and (p_kind is null or t.kind = p_kind)
$$;
