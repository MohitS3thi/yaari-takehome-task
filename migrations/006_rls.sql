-- 006_rls.sql
-- Who can do what.
--   app_backend   the trusted API: may call the write functions, reads no table directly.
--   app_customer  a signed-in customer: reads own rows only, writes nothing directly.
--   app_pro       a signed-in Pro:      reads own rows only, writes nothing directly.
-- Identity: the API sets `app.user_id` per request (from its verified session).
-- No value means NULL, and NULL matches no row: fail closed.

create role app_backend nologin;
create role app_customer nologin;
create role app_pro nologin;

create function current_app_user() returns uuid
language sql stable as $$
  select nullif(current_setting('app.user_id', true), '')::uuid
$$;

-- Postgres lets PUBLIC execute every new function by default. Take that away.
revoke execute on all functions in schema public from public;
grant execute on function current_app_user() to app_customer, app_pro;
grant execute on function create_job, submit_offer, record_tap, accept_offer,
                          record_payment_held, approve_work, refund
  to app_backend;

-- RLS on every table. A table with RLS on and no policy for a role shows it nothing.
alter table customers        enable row level security;
alter table pros             enable row level security;
alter table jobs             enable row level security;
alter table offers           enable row level security;
alter table accept_taps      enable row level security;
alter table bookings         enable row level security;
alter table ledger_txns      enable row level security;
alter table ledger_entries   enable row level security;
alter table webhook_inbox    enable row level security;
alter table settings         enable row level security;
alter table commission_tiers enable row level security;

-- Read rights. Nothing else is granted: no insert/update/delete, no people tables,
-- no inbox, no settings.
grant select on jobs, offers, bookings, ledger_entries to app_customer;
grant select on offers, bookings, ledger_entries to app_pro;

-- Customers
create policy customer_reads_own_jobs on jobs for select to app_customer
  using (customer_id = current_app_user());
create policy customer_reads_offers_on_own_jobs on offers for select to app_customer
  using (exists (select 1 from jobs j where j.id = offers.job_id and j.customer_id = current_app_user()));
create policy customer_reads_own_bookings on bookings for select to app_customer
  using (customer_id = current_app_user());
create policy customer_reads_own_ledger_lines on ledger_entries for select to app_customer
  using (account = 'customer' and customer_id = current_app_user());

-- Pros
create policy pro_reads_own_offers on offers for select to app_pro
  using (pro_id = current_app_user());
create policy pro_reads_own_bookings on bookings for select to app_pro
  using (pro_id = current_app_user());
create policy pro_reads_own_ledger_lines on ledger_entries for select to app_pro
  using (account = 'pro' and pro_id = current_app_user());

-- Escrow and Yaari lines match no policy, so no customer or Pro ever sees them.

-- A Pro's balance. security_invoker makes the view run with the reader's rights,
-- so the ledger_entries policy still applies (a plain view would bypass RLS).
create view pro_balance with (security_invoker = true) as
  select pro_id, sum(amount_pence)::bigint as balance_pence
  from ledger_entries
  where account = 'pro'
  group by pro_id;
grant select on pro_balance to app_pro;
