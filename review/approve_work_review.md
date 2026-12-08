# Part 5: review of the given `approve_work`

```sql
create function approve_work(b uuid) returns void language plpgsql as $$
declare amt numeric;
begin
  select price into amt from bookings where id = b;
  update bookings set status = 'released' where id = b;
  insert into ledger(booking, account, amount) values (b, 'pro', amt * 0.85);
  insert into ledger(booking, account, amount) values (b, 'yaari', amt * 0.15);
end $$;
```

## Bugs, most money-losing first

1. **No status check, so approving twice pays twice.** Nothing stops a second call. It also pays
   out on a booking that was **never paid**, and on one that was **already refunded**. In each case
   money is created from nothing, as much as the full price every time.
2. **No row lock (race).** Two concurrent calls (a double tap, or an API retry) both read the
   booking and both insert payouts. Adding a status check alone does not fix this. The check needs
   `SELECT ... FOR UPDATE` so the second call waits and then sees `released`.
3. **It pays `price`, not what is actually held.** After a partial refund, escrow holds less than
   the price, but the Pro and Yaari still receive the full price. Refunded money is paid out a
   second time.
4. **It is not double-entry.** It credits the Pro and Yaari but debits nothing: no escrow line
   comes down. Each call adds `price` of brand-new money to the books. The ledger never sums to
   zero, and nothing in the database would notice.
5. **Rounding creates or loses pence.** `amt * 0.85` and `amt * 0.15` are each rounded on their
   own. If the column is an integer, Postgres rounds half away from zero. For 1010p that gives
   `858.50 → 859` and `151.50 → 152`, a total of **1011p, so 1p is created**. I checked this in
   Postgres 16. If the column is numeric, it stores fractional pence that no bank can pay. The rule
   that "odd pence go to the Pro" is also not met.
6. **The `'pro'` line does not say which Pro.** Per-Pro balances and payouts are impossible, so the
   money is effectively unattributable.
7. **A missing booking fails silently.** `select into` finds nothing, so `amt` is NULL and the
   update touches 0 rows. Then NULL amounts are inserted, or it fails with a confusing not-null
   error. It needs `if not found then raise`.
8. **Commission is hard-coded, and in two places.** `0.85` and `0.15` can drift apart (for example
   someone edits one to `0.16`, giving 101%). The commission should be one setting, read in one
   place, with the Pro getting `total − commission`.
9. **`numeric` for money.** Money should be integer pence.
10. **No authorisation, no audit.** By default PUBLIC can execute any new function. There is no
    check of who may approve. There is no ledger transaction id grouping the two lines, and no
    release timestamp.

## Fixed version

This is the version in `migrations/005_money.sql`. It is tested in `tests/50_money.sql`, and
`EXECUTE` is limited to `app_backend` in `006_rls.sql`.

```sql
create function approve_work(p_booking_id uuid)
returns bigint
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_booking bookings;
  v_held    bigint;
  v_yaari   bigint;
  v_txn_id  bigint;
begin
  select * into v_booking from bookings where id = p_booking_id for update;    -- fixes 2
  if not found then
    raise exception 'booking % not found', p_booking_id;                        -- fixes 7
  end if;
  if v_booking.status <> 'held' then                                             -- fixes 1
    raise exception 'booking % is %: only a held booking can be approved', p_booking_id, v_booking.status;
  end if;

  v_held := booking_balance(p_booking_id, 'escrow');                             -- fixes 3
  v_yaari := v_held * v_booking.commission_bps / 10000;                          -- fixes 5, 8, 9

  insert into ledger_txns (booking_id, kind) values (p_booking_id, 'release')
  returning id into v_txn_id;
  perform ledger_line(v_txn_id, 'escrow', -v_held);                              -- fixes 4
  perform ledger_line(v_txn_id, 'pro', v_held - v_yaari, p_pro_id => v_booking.pro_id);  -- fixes 6
  perform ledger_line(v_txn_id, 'yaari', v_yaari);

  update bookings set status = 'released', released_at = app_now() where id = p_booking_id;
  return v_txn_id;
end $$;
```

The database also guards against any future function that repeats bugs 4 and 5. A deferred
constraint trigger rejects at COMMIT any ledger transaction whose lines do not sum to zero.
