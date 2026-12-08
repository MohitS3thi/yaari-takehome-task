-- 001_schema.sql
-- Core tables. Rules a database can enforce on its own live here as keys,
-- unique, check and not null. Money is always bigint pence, never numeric.

create table customers (
  id         uuid primary key default gen_random_uuid(),
  name       text not null check (length(trim(name)) > 0),
  created_at timestamptz not null default now()
);

create table pros (
  id         uuid primary key default gen_random_uuid(),
  name       text not null check (length(trim(name)) > 0),
  trade      text not null check (trade in ('plumber', 'electrician', 'carpenter', 'painter', 'cleaner')),
  verified   boolean not null default false,
  created_at timestamptz not null default now()
);

create table jobs (
  id               uuid primary key default gen_random_uuid(),
  customer_id      uuid not null references customers(id),
  description      text not null check (length(trim(description)) > 0),
  status           text not null default 'open' check (status in ('open', 'booked')),
  created_at       timestamptz not null,
  window_closes_at timestamptz not null,
  check (window_closes_at > created_at)
);
create index jobs_customer_idx on jobs (customer_id);

create table offers (
  id          uuid primary key default gen_random_uuid(),
  job_id      uuid not null references jobs(id),
  pro_id      uuid not null references pros(id),
  price_pence bigint not null check (price_pence > 0),
  status      text not null default 'live' check (status in ('live', 'replaced')),
  created_at  timestamptz not null
);
-- One live offer per Pro per job. A new offer marks the old one 'replaced'.
create unique index one_live_offer_per_pro_per_job on offers (job_id, pro_id) where status = 'live';

-- A tap is the customer's "I pick this offer", stamped by the database clock.
-- accept_offer may run later (lock wait, retry); the tap time decides.
create table accept_taps (
  id          bigint generated always as identity primary key,
  offer_id    uuid not null references offers(id),
  customer_id uuid not null references customers(id),
  tapped_at   timestamptz not null
);

create table bookings (
  id             uuid primary key default gen_random_uuid(),
  job_id         uuid not null unique references jobs(id),    -- a job is booked at most once
  offer_id       uuid not null unique references offers(id),
  tap_id         bigint not null unique references accept_taps(id),
  customer_id    uuid not null references customers(id),
  pro_id         uuid not null references pros(id),
  price_pence    bigint not null check (price_pence > 0),
  commission_bps int not null check (commission_bps between 0 and 10000),  -- snapshot at accept
  status         text not null default 'awaiting_payment'
                 check (status in ('awaiting_payment', 'held', 'released', 'refunded')),
  created_at     timestamptz not null,
  released_at    timestamptz,
  check ((status = 'released') = (released_at is not null))
);
create index bookings_customer_idx on bookings (customer_id);
create index bookings_pro_idx on bookings (pro_id);

-- Double-entry ledger. One ledger_txn per money movement; its entries sum to zero
-- (enforced by triggers in 003). Signs: + means the account gains money.
create table ledger_txns (
  id         bigint generated always as identity primary key,
  booking_id uuid not null references bookings(id),
  kind       text not null check (kind in ('payment', 'release', 'refund')),
  created_at timestamptz not null default now()
);
create index ledger_txns_booking_idx on ledger_txns (booking_id);
-- Backstop: money can be taken for a booking only once, whatever the webhook does.
create unique index one_payment_per_booking on ledger_txns (booking_id) where kind = 'payment';

create table ledger_entries (
  id           bigint generated always as identity primary key,
  txn_id       bigint not null references ledger_txns(id),
  account      text not null check (account in ('customer', 'escrow', 'pro', 'yaari')),
  customer_id  uuid references customers(id),
  pro_id       uuid references pros(id),
  amount_pence bigint not null check (amount_pence <> 0),
  -- A customer line names its customer, a pro line names its Pro, nothing else does.
  check ((account = 'customer') = (customer_id is not null)),
  check ((account = 'pro') = (pro_id is not null))
);
create index ledger_entries_txn_idx on ledger_entries (txn_id);
create index ledger_entries_pro_idx on ledger_entries (pro_id) where pro_id is not null;
create index ledger_entries_customer_idx on ledger_entries (customer_id) where customer_id is not null;

-- Every Stripe event we have seen. The event id is the primary key
create table webhook_inbox (
  stripe_event_id text primary key,
  booking_id      uuid not null references bookings(id),
  amount_pence    bigint not null,
  status          text not null check (status in ('processed', 'ignored', 'rejected')),
  note            text,
  received_at     timestamptz not null default now()
);
