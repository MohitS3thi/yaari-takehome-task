-- record_payment_held: idempotent, safe with repeats and out-of-order events.
begin;
\i /tests/helpers.sql

select pg_temp.make_booking(:'customer_a', :'pro_a', 10000) as b \gset

select pg_temp.ok(record_payment_held(:'b', 10000, 'evt_2') = 'processed',
  'first payment event is processed');
select pg_temp.ok(record_payment_held(:'b', 10000, 'evt_2') = 'duplicate',
  'same event delivered twice is a no-op');
-- evt_1 was sent earlier by Stripe but arrives after evt_2.
select pg_temp.ok(record_payment_held(:'b', 10000, 'evt_1') = 'ignored',
  'older event with another id arriving late is ignored');
select pg_temp.ok(
  (select count(*) from ledger_txns where booking_id = :'b' and kind = 'payment') = 1
  and booking_balance(:'b', 'escrow') = 10000
  and (select status from bookings where id = :'b') = 'held',
  'money is held exactly once');

-- Out of order across the lifecycle: a replay after the money was released.
select approve_work(:'b');
select pg_temp.ok(record_payment_held(:'b', 10000, 'evt_2') = 'duplicate'
                  and record_payment_held(:'b', 10000, 'evt_3') = 'ignored'
                  and booking_balance(:'b', 'escrow') = 0,
  'events after release move no money');

-- Wrong amount first, then the right one.
select pg_temp.make_booking(:'customer_b', :'pro_b', 7000) as b2 \gset
select pg_temp.ok(record_payment_held(:'b2', 6999, 'evt_bad') = 'rejected'
                  and booking_balance(:'b2', 'escrow') = 0
                  and (select status from bookings where id = :'b2') = 'awaiting_payment',
  'wrong amount is stored as rejected and moves no money');
select pg_temp.ok(record_payment_held(:'b2', 7000, 'evt_good') = 'processed',
  'correct event after a rejected one is processed');

select pg_temp.throws(
  $$select record_payment_held('99999999-0000-0000-0000-000000000000', 100, 'evt_x')$$,
  'not found', 'event for an unknown booking fails (Stripe will retry)');
select pg_temp.ok(not exists (select 1 from webhook_inbox where stripe_event_id = 'evt_x'),
  'failed event is not stored, so the retry is processed');

select pg_temp.throws(
  format($$insert into ledger_txns (booking_id, kind) values (%L, 'payment')$$, :'b2'),
  'one_payment_per_booking', 'database itself blocks a second payment txn per booking');

rollback;
