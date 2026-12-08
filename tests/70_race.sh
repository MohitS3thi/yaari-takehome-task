#!/usr/bin/env bash
# Accept race with two real, concurrent sessions.
# The customer tapped two different offers on one job (two devices). Session A
# accepts and holds its transaction open for 2 s; session B tries meanwhile.
# Expected: B waits on A's row lock on the job, then fails with "already booked".
# Exactly one booking exists. This test commits its rows (it cannot run in one
# transaction), using fresh ids so it can run any number of times.
set -u
export PGUSER=postgres PGDATABASE=yaari
q() { psql -X -qtA -v ON_ERROR_STOP=1 -c "$1"; }
fail() { echo "FAIL: $1"; exit 1; }

customer_a=11111111-0000-0000-0000-000000000001
pro_a=22222222-0000-0000-0000-000000000001
pro_b=22222222-0000-0000-0000-000000000002

job=$(q "select create_job('$customer_a', 'Race test')")
o1=$(q "select submit_offer('$job', '$pro_a', 10000)")
o2=$(q "select submit_offer('$job', '$pro_b', 9000)")
t1=$(q "select record_tap('$o1', '$customer_a')")
t2=$(q "select record_tap('$o2', '$customer_a')")

psql -X -q -v ON_ERROR_STOP=1 > /tmp/race_a.out 2>&1 <<SQL &
begin;
select accept_offer($t1);
select pg_sleep(2);
commit;
SQL
pid_a=$!

sleep 0.5
psql -X -q -v ON_ERROR_STOP=1 -c "select accept_offer($t2)" > /tmp/race_b.out 2>&1 &
pid_b=$!

sleep 0.7
waiting=$(q "select count(*) from pg_stat_activity
             where wait_event_type = 'Lock' and query like '%accept_offer($t2)%'")

wait $pid_a; rc_a=$?
wait $pid_b; rc_b=$?

[ "$waiting" = "1" ] || fail "session B was not waiting on A's lock (waiting=$waiting)"
echo "PASS: race: session B waited on session A's row lock on the job"
[ $rc_a -eq 0 ] || fail "race: session A failed: $(cat /tmp/race_a.out)"
grep -q 'already booked' /tmp/race_b.out || fail "race: session B did not get 'already booked': $(cat /tmp/race_b.out)"
echo "PASS: race: first tap wins, second fails with 'already booked'"
n=$(q "select count(*) from bookings where job_id = '$job'")
[ "$n" = "1" ] || fail "race: expected 1 booking, found $n"
echo "PASS: race: exactly one booking for the job"
