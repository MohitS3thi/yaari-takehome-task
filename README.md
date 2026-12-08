# Yaari take-home: Postgres engineer

Plain SQL on PostgreSQL 16. The rules live in the database: constraints, functions, triggers and
row-level security.

## Run

```
docker compose up -d --wait
```

Runs `migrations/001…007` on a fresh in-memory database (`localhost:54329`, user and password
`postgres`, database `yaari`).

## Test

```
docker compose exec db bash /tests/run.sh
```

69 checks in 8 files; exits non-zero on any failure. The SQL tests roll back. `70_race.sh` (two
real concurrent sessions) and `80_commit_zero_sum.sh` (a real COMMIT) commit fresh rows, so the
suite can be re-run.

## Layout

```
migrations/001_schema.sql    tables and constraints
migrations/002_settings.sql  settings, commission_tiers, app_now()
migrations/003_ledger.sql    zero-sum and append-only triggers, balance helper
migrations/004_offers.sql    create_job, submit_offer, record_tap, accept_offer
migrations/005_money.sql     record_payment_held, approve_work, refund
migrations/006_rls.sql       roles, grants, policies, pro_balance view
migrations/007_seed.sql      fake people
review/approve_work_review.md  Part 5
```

## Decisions

- **Money** is `bigint` pence everywhere.
- **Time** comes only from `app_now()`. The `app.now` override works only while
  `settings.allow_clock_override` is true. It is off by default; the tests turn it on.
- **Offer window** is open while `app_now() < window_closes_at` (job time + 120 s, stored on the
  job). At exactly 120 s it is closed.
- **One live offer per Pro per job** is a partial unique index. A new offer marks the old one
  `replaced` instead of overwriting the price, so a tap on the old price fails rather than
  charging a price the customer never saw.
- **Accept race:** `accept_offer` locks the job row (`SELECT … FOR UPDATE`). The loser waits,
  then sees `booked` and gets "already booked". `bookings.job_id UNIQUE` is the backstop. I chose
  this over SERIALIZABLE for a deterministic error with no retry loop.
- **Late accept:** `record_tap` stamps the tap with the database clock. `accept_offer(tap_id)`
  checks `tapped_at < window_closes_at`, not the current time.
- **Ledger** is double-entry; `+` means the account gains. A deferred constraint trigger rejects
  any txn that does not sum to zero at COMMIT. Triggers block UPDATE, DELETE and TRUNCATE, so
  corrections are reversing txns. One `payment` txn per booking. Balances are always sums.

  | Event | Lines |
  |---|---|
  | payment X | customer −X, escrow +X |
  | approve, H held | escrow −H, pro +(H − C), yaari +C |
  | refund R | escrow −R, customer +R |

- **Webhooks:** `stripe_event_id` is the primary key, inserted with `on conflict do nothing`.
  Same event again: `duplicate`, nothing moves. Booking already paid: stored as `ignored`. Wrong
  amount: stored as `rejected` for a human (not raised, so Stripe stops retrying). Unknown
  booking: raises, so Stripe retries.
- **Commission:** `commission_tiers`, highest tier at or below the price wins, seeded at 15%. The
  rate is snapshotted onto the booking at accept. Yaari gets `held * bps / 10000` rounded down;
  the Pro gets the rest, so the odd penny goes to the Pro (1001p: 851 / 150).
- **`approve_work`** requires a `held` booking (locked) and releases the current escrow balance,
  so earlier partial refunds are respected.
- **Refunds:** partial refunds are allowed while held, never more than escrow still holds
  (checked under the booking lock). A full refund marks the booking `refunded`. After release,
  `refund()` refuses: taking money back from a paid Pro is a dispute for a person to decide.
- **RLS:** `app_customer` and `app_pro` are read-only. The user id comes from `app.user_id`; if
  unset, they see nothing. Customers see their own jobs, bookings, customer ledger lines and
  offers on their jobs. Pros see their own offers, bookings, Pro ledger lines and `pro_balance`
  (`security_invoker`, so RLS applies). Writes go only through `SECURITY DEFINER` functions
  granted to `app_backend`; EXECUTE is revoked from PUBLIC.

## Skipped, and with more time

Skipped: weekly payouts, distance matching, `EXPLAIN` tuning. With more time: JWT identity, a dedicated owner role, many-session race test.

## Where I used AI

I used Claude AI plan mode to draft a the migrations and required variables, and their types. Then i used claude to create the functions that are used such as create_job, submit_offer, accept_offer. Used AI to help decide the Decisions, RLS rules, review the function and list its Bugs. The test parametres were decided by claude so that no errors were left behind in the model. Ai was used to also make the SQL easily readable so that it is easy to run on other machines. A simple readme was initially drafted but AI was used to create the final well formatted readme file.
