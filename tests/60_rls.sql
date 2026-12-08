-- Row-level security, proven by switching roles. Data is made as the owner, then
-- read as app_customer / app_pro. (The owner and superusers bypass RLS, so every
-- check below runs under SET ROLE.)
begin;
\i /tests/helpers.sql

-- Customer A books Pro A; Customer B books Pro B. Both paid and approved, so every account has lines.
select pg_temp.make_booking(:'customer_a', :'pro_a', 5000) as ab \gset
select record_payment_held(:'ab', 5000, 'evt_ab');
select approve_work(:'ab');
select pg_temp.make_booking(:'customer_b', :'pro_b', 7000) as bb \gset
select record_payment_held(:'bb', 7000, 'evt_bb');
select approve_work(:'bb');

----------------------------------------------------------------- Customer A
set local role app_customer;
set local app.user_id = :'customer_a';

select pg_temp.ok(
  (select count(*) from jobs) > 0
  and not exists (select 1 from jobs where customer_id <> :'customer_a'),
  'customer sees only her own jobs');
select pg_temp.ok(
  exists (select 1 from bookings where id = :'ab')
  and not exists (select 1 from bookings where customer_id <> :'customer_a'),
  'customer sees only her own bookings');
select pg_temp.ok(
  (select count(*) from offers) > 0
  and not exists (select 1 from offers o join bookings b on b.offer_id = o.id where b.id = :'bb'),
  'customer sees offers on her jobs only');
select pg_temp.ok(
  (select count(*) from ledger_entries) > 0
  and not exists (select 1 from ledger_entries where account <> 'customer' or customer_id <> :'customer_a'),
  'customer sees only her own ledger lines (no escrow, Pro or Yaari lines)');
select pg_temp.throws('select * from pro_balance', 'permission denied',
  'customer cannot read Pro balances');
select pg_temp.throws('select * from webhook_inbox', 'permission denied',
  'customer cannot read the webhook inbox');
select pg_temp.throws(format('select approve_work(%L)', :'ab'), 'permission denied',
  'customer cannot call money functions directly');
select pg_temp.throws(format($$insert into jobs (customer_id, description, created_at, window_closes_at)
                               values (%L, 'x', now(), now() + interval '1 minute')$$, :'customer_a'),
  'permission denied', 'customer cannot write tables directly');

set local app.user_id = :'customer_b';
select pg_temp.ok(
  not exists (select 1 from bookings where id = :'ab')
  and not exists (select 1 from ledger_entries where customer_id = :'customer_a'),
  'another customer cannot see Customer A''s booking or ledger lines');

set local app.user_id = '';
select pg_temp.ok(
  (select count(*) from jobs) = 0 and (select count(*) from ledger_entries) = 0,
  'no user id set: customer role sees nothing');

reset role;

----------------------------------------------------------------- Pro A
set local role app_pro;
set local app.user_id = :'pro_a';

select pg_temp.ok(
  (select count(*) from offers) > 0
  and not exists (select 1 from offers where pro_id <> :'pro_a'),
  'Pro sees only her own offers');
select pg_temp.ok(
  exists (select 1 from bookings where id = :'ab')
  and not exists (select 1 from bookings where pro_id <> :'pro_a'),
  'Pro sees only her own bookings');
select pg_temp.ok(
  (select balance_pence from pro_balance where pro_id = :'pro_a')
    = (select sum(amount_pence) from ledger_entries)
  and (select count(*) from pro_balance) = 1,
  'Pro sees only her own balance');
select pg_temp.ok(
  not exists (select 1 from ledger_entries where account <> 'pro' or pro_id <> :'pro_a'),
  'Pro sees only her own ledger lines (no customer, escrow or Yaari lines)');
select pg_temp.throws('select * from jobs', 'permission denied',
  'Pro cannot read customers'' jobs table');
select pg_temp.throws('select * from customers', 'permission denied',
  'Pro cannot read customer details');

set local app.user_id = :'pro_b';
select pg_temp.ok(
  not exists (select 1 from pro_balance where pro_id = :'pro_a')
  and not exists (select 1 from offers where pro_id = :'pro_a'),
  'another Pro cannot see Pro A''s balance or offers');

reset role;

----------------------------------------------------------------- backend
set local role app_backend;
select pg_temp.throws('select * from bookings', 'permission denied',
  'backend role reads no table directly, it only calls functions');
reset role;

rollback;
