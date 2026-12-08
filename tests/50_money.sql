-- approve_work, commission settings, refund limits, refund after release.
begin;
\i /tests/helpers.sql

-- Approve
select pg_temp.make_booking(:'customer_a', :'pro_a', 1001) as b \gset
select pg_temp.throws(format('select approve_work(%L)', :'b'),
  'only a held booking', 'cannot approve before payment is held');

select record_payment_held(:'b', 1001, 'evt_m1');
select approve_work(:'b');
select pg_temp.ok(
  pg_temp.lines(:'b', 'pro') = 851 and pg_temp.lines(:'b', 'yaari') = 150
  and booking_balance(:'b', 'escrow') = 0,
  '1001p splits 851 to the Pro and 150 to Yaari (odd pence to the Pro)');

select pg_temp.throws(format('select approve_work(%L)', :'b'),
  'only a held booking', 'approving twice is rejected');
select pg_temp.ok(
  (select count(*) from ledger_txns where booking_id = :'b' and kind = 'release') = 1,
  'second approval moved no money');

-- Refunds
select pg_temp.make_booking(:'customer_b', :'pro_b', 10000) as r \gset
select pg_temp.throws(format('select refund(%L, 100)', :'r'),
  'only a held booking', 'cannot refund before payment');
select record_payment_held(:'r', 10000, 'evt_r1');
select refund(:'r', 3000);
select refund(:'r', 2000);
select pg_temp.ok(booking_balance(:'r', 'escrow') = 5000 and pg_temp.lines(:'r', 'customer') = -5000,
  'two partial refunds come out of escrow');
select pg_temp.throws(format('select refund(%L, 5001)', :'r'),
  'exceeds the', 'refund above what is still held is rejected');
select pg_temp.throws(format('select refund(%L, 0)', :'r'),
  'must be positive', 'zero refund is rejected');

select approve_work(:'r');
select pg_temp.ok(pg_temp.lines(:'r', 'pro') = 4250 and pg_temp.lines(:'r', 'yaari') = 750,
  'approval releases only what is still held');
select pg_temp.throws(format('select refund(%L, 100)', :'r'),
  'open a dispute', 'refund after the Pro was paid is refused');

-- Full refund while held: customer is made whole, booking can no longer be approved.
select pg_temp.make_booking(:'customer_b', :'pro_b', 8000) as f \gset
select record_payment_held(:'f', 8000, 'evt_f1');
select refund(:'f', 5000);
select refund(:'f', 3000);
select pg_temp.ok(
  (select status from bookings where id = :'f') = 'refunded'
  and pg_temp.lines(:'f', 'customer') = 0 and booking_balance(:'f', 'escrow') = 0,
  'full refund leaves the customer exactly where they started');
select pg_temp.throws(format('select approve_work(%L)', :'f'),
  'only a held booking', 'a fully refunded booking cannot be approved');

-- Commission is a setting, fixed on the booking when the offer is accepted.
select pg_temp.make_booking(:'customer_a', :'pro_a', 2000) as s \gset
update commission_tiers set rate_bps = 2000 where min_price_pence = 0;
select record_payment_held(:'s', 2000, 'evt_s1');
select approve_work(:'s');
select pg_temp.ok(pg_temp.lines(:'s', 'yaari') = 300,
  'changing the rate does not touch bookings already made');

select pg_temp.make_booking(:'customer_a', :'pro_a', 2000) as s2 \gset
select pg_temp.ok((select commission_bps from bookings where id = :'s2') = 2000,
  'changed rate applies to new bookings');

insert into commission_tiers values (50000, 1000);   -- a new tier: 10% from 500 pounds
select pg_temp.make_booking(:'customer_a', :'pro_a', 60000) as big \gset
select pg_temp.ok((select commission_bps from bookings where id = :'big') = 1000,
  'new commission tier applies by price');

-- Whole ledger after everything above
select pg_temp.ok(
  not exists (select 1 from ledger_entries group by txn_id having sum(amount_pence) <> 0)
  and (select sum(amount_pence) from ledger_entries) = 0,
  'every ledger txn sums to zero, and so does the whole ledger');

rollback;
