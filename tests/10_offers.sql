-- Offers: 120-second window boundary, one live offer per Pro, who may offer.
begin;
\i /tests/helpers.sql

set local app.now = '2026-12-07 10:00:00+00';
select create_job(:'customer_a', 'Leaking kitchen tap') as job \gset

select pg_temp.ok(
  (select window_closes_at from jobs where id = :'job') = '2026-12-07 10:02:00+00',
  'window closes 120 s after the job is posted');

set local app.now = '2026-12-07 10:01:59.999+00';
select submit_offer(:'job', :'pro_a', 9000) as offer1 \gset
select pg_temp.ok(
  (select status from offers where id = :'offer1') = 'live',
  'offer at 119.999 s is accepted');

select submit_offer(:'job', :'pro_a', 8500) as offer2 \gset
select pg_temp.ok(
  (select count(*) from offers where job_id = :'job' and pro_id = :'pro_a' and status = 'live') = 1
  and (select status from offers where id = :'offer1') = 'replaced'
  and (select price_pence from offers where id = :'offer2') = 8500,
  'second offer from the same Pro replaces the first');

select pg_temp.throws(
  format($$insert into offers (job_id, pro_id, price_pence, created_at) values (%L, %L, 100, now())$$, :'job', :'pro_a'),
  'one_live_offer_per_pro_per_job',
  'database itself blocks a second live offer (unique index)');

select pg_temp.throws(format('select submit_offer(%L, %L, 7000)', :'job', :'pro_c'),
  'not verified', 'unverified Pro cannot offer');
select pg_temp.throws(format('select submit_offer(%L, %L, 0)', :'job', :'pro_b'),
  'price_pence_check', 'zero price is rejected');

set local app.now = '2026-12-07 10:02:00+00';
select pg_temp.throws(format('select submit_offer(%L, %L, 7000)', :'job', :'pro_b'),
  'window for job', 'offer at exactly 120 s is rejected');

-- The clock override is off unless settings allow it (it is off in production).
update settings set allow_clock_override = false;
select pg_temp.ok(app_now() = now(), 'app.now is ignored when clock override is off');

rollback;
