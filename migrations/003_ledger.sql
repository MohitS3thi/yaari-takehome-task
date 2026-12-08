-- 003_ledger.sql

-- Zero-sum: checked at COMMIT (deferred), because entries go in one row at a time
-- and the sum is only zero once all lines of the transaction are in.
create function ledger_entries_balanced() returns trigger
language plpgsql as $$
declare
  v_sum bigint;
begin
  select sum(amount_pence) into v_sum from ledger_entries where txn_id = new.txn_id;
  if v_sum <> 0 then
    raise exception 'ledger txn % does not sum to zero (sum = %)', new.txn_id, v_sum;
  end if;
  return null;
end $$;

create constraint trigger ledger_entries_balanced
  after insert on ledger_entries
  deferrable initially deferred
  for each row execute function ledger_entries_balanced();

-- Append-only: mistakes are fixed by posting a reversing txn, never by editing history.
create function ledger_append_only() returns trigger
language plpgsql as $$
begin
  raise exception '% is append-only: post a reversing transaction instead', tg_table_name;
end $$;

create trigger ledger_entries_append_only before update or delete or truncate on ledger_entries
  for each statement execute function ledger_append_only();
create trigger ledger_txns_append_only before update or delete or truncate on ledger_txns
  for each statement execute function ledger_append_only();

-- Helpers. Balances are always a sum over the ledger; no stored balance can drift.
create function booking_balance(p_booking_id uuid, p_account text) returns bigint
language sql stable as $$
  select coalesce(sum(e.amount_pence), 0)::bigint
  from ledger_entries e
  join ledger_txns t on t.id = e.txn_id
  where t.booking_id = p_booking_id and e.account = p_account
$$;

-- Writes one line; skips zero amounts (e.g. a 0% commission line).
create function ledger_line(p_txn_id bigint, p_account text, p_amount_pence bigint,
                            p_customer_id uuid default null, p_pro_id uuid default null)
returns void language sql as $$
  insert into ledger_entries (txn_id, account, customer_id, pro_id, amount_pence)
  select p_txn_id, p_account, p_customer_id, p_pro_id, p_amount_pence
  where p_amount_pence <> 0
$$;
