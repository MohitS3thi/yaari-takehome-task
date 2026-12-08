-- Ledger: zero-sum and append-only are enforced by the database, not by the functions.
-- (The real COMMIT-time check is tested in 80_commit_zero_sum.sh; here we ask the
-- deferred trigger to fire immediately so we can catch the error inside one transaction.)
begin;
\i /tests/helpers.sql

select pg_temp.make_booking(:'customer_a', :'pro_a', 1001) as b \gset
select record_payment_held(:'b', 1001, 'evt_l1');

set constraints ledger_entries_balanced immediate;
insert into ledger_txns (booking_id, kind) values (:'b', 'refund') returning id as t \gset

select pg_temp.throws(
  format($$insert into ledger_entries (txn_id, account, customer_id, amount_pence) values (%s, 'customer', %L, 500)$$, :t, :'customer_a'),
  'does not sum to zero', 'one-sided ledger entry is rejected');

select pg_temp.throws(
  format($$insert into ledger_entries (txn_id, account, customer_id, amount_pence) values (%s, 'pro', %L, 500)$$, :t, :'customer_a'),
  'ledger_entries_check', 'pro line must name a Pro, not a customer');

select pg_temp.throws('update ledger_entries set amount_pence = amount_pence + 1',
  'append-only', 'ledger lines cannot be edited');
select pg_temp.throws('delete from ledger_txns',
  'append-only', 'ledger txns cannot be deleted');

rollback;
