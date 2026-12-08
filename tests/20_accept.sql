-- Accept: late processing of an in-window tap, late taps, replaced offers, booked once.
-- (Two truly concurrent sessions are tested in 70_race.sh.)
begin;
\i /tests/helpers.sql

set local app.now = '2026-12-07 10:00:00+00';
select create_job(:'customer_a', 'Boiler service') as job \gset
select submit_offer(:'job', :'pro_a', 12000) as offer_a \gset
select submit_offer(:'job', :'pro_b', 11000) as offer_b \gset

-- Two taps inside the window, at 119 s.
set local app.now = '2026-12-07 10:01:59+00';
select record_tap(:'offer_b', :'customer_a') as tap_b \gset
select record_tap(:'offer_a', :'customer_a') as tap_a \gset

-- Processed at 200 s, after the window closed: allowed, because the tap was inside it.
set local app.now = '2026-12-07 10:03:20+00';
select accept_offer(:tap_b) as booking \gset
select pg_temp.ok(
  (select status from jobs where id = :'job') = 'booked'
  and (select price_pence from bookings where id = :'booking') = 11000
  and (select pro_id from bookings where id = :'booking') = :'pro_b',
  'tap at 119 s accepted even though processed at 200 s');

select pg_temp.ok(
  (select commission_bps from bookings where id = :'booking') = 1500,
  'booking snapshots the commission rate');

select pg_temp.throws(format('select accept_offer(%s)', :tap_a),
  'already booked', 'second tap on the same job loses');
select pg_temp.throws(
  format($$insert into bookings (job_id, offer_id, tap_id, customer_id, pro_id, price_pence, commission_bps, created_at)
           values (%L, %L, %s, %L, %L, 12000, 1500, now())$$, :'job', :'offer_a', :tap_a, :'customer_a', :'pro_a'),
  'bookings_job_id_key', 'database itself blocks a second booking (unique job_id)');
select pg_temp.throws(format('select submit_offer(%L, %L, 5000)', :'job', :'pro_a'),
  'already booked', 'no offers on a booked job');

-- A second job for the late-tap and replaced-offer cases.
set local app.now = '2026-12-07 11:00:00+00';
select create_job(:'customer_a', 'Radiator bleed') as job2 \gset
select submit_offer(:'job2', :'pro_a', 5000) as offer2 \gset

set local app.now = '2026-12-07 11:00:30+00';
select record_tap(:'offer2', :'customer_a') as tap_old \gset
select submit_offer(:'job2', :'pro_a', 6000) as offer2b \gset
select pg_temp.throws(format('select accept_offer(%s)', :tap_old),
  'no longer live', 'tap on a replaced offer is rejected');

select record_tap(:'offer2b', :'customer_b') as tap_other \gset
select pg_temp.throws(format('select accept_offer(%s)', :tap_other),
  'customer who posted', 'another customer cannot accept on my job');

set local app.now = '2026-12-07 11:02:00+00';
select record_tap(:'offer2b', :'customer_a') as tap_late \gset
select pg_temp.throws(format('select accept_offer(%s)', :tap_late),
  'after the window closed', 'tap at exactly 120 s is rejected');

rollback;
