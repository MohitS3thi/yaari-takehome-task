#!/usr/bin/env bash
# The zero-sum rule at real COMMIT time (the deferred trigger, not set immediate).
# Commits a fresh booking to attach the bad txns to; the bad txns themselves never land.
set -u
export PGUSER=postgres PGDATABASE=yaari
fail() { echo "FAIL: $1"; exit 1; }

out=$(psql -X -q 2>&1 <<'SQL'
\set customer_a   11111111-0000-0000-0000-000000000001
\set pro_a 22222222-0000-0000-0000-000000000001
select create_job(:'customer_a', 'Commit test') as job \gset
select submit_offer(:'job', :'pro_a', 1000) as offer \gset
select accept_offer(record_tap(:'offer', :'customer_a')) as b \gset

begin;
insert into ledger_txns (booking_id, kind) values (:'b', 'refund') returning id as t1 \gset
insert into ledger_entries (txn_id, account, customer_id, amount_pence) values (:t1, 'customer', :'customer_a', 500);
insert into ledger_entries (txn_id, account, amount_pence) values (:t1, 'escrow', -400);
commit;

select 'LEFT=' || count(*) from ledger_txns where booking_id = :'b';
SQL
)

echo "$out" | grep -q 'does not sum to zero' || fail "unbalanced txn was not rejected at commit: $out"
echo "PASS: commit: unbalanced ledger txn is rejected at COMMIT"
echo "$out" | grep -q 'LEFT=0' || fail "rejected txn left rows behind: $out"
echo "PASS: commit: nothing from the rejected txn was stored"
