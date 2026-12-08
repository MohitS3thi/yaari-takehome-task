-- 004_offers.sql
-- create_job, submit_offer, record_tap, accept_offer.
-- Window rule: open while app_now() < window_closes_at. At exactly 120 s it is closed.
-- Write functions are SECURITY DEFINER: callers get EXECUTE only, never table rights (see 006).

create function create_job(p_customer_id uuid, p_description text)
returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_now    timestamptz := app_now();
  v_job_id uuid;
begin
  insert into jobs (customer_id, description, created_at, window_closes_at)
  select p_customer_id, p_description, v_now,
         v_now + make_interval(secs => s.offer_window_seconds)
  from settings s
  returning id into v_job_id;
  return v_job_id;
end $$;

create function submit_offer(p_job_id uuid, p_pro_id uuid, p_price_pence bigint)
returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_job      jobs;
  v_pro      pros;
  v_offer_id uuid;
begin
  -- Lock the job: offers and accepts on one job happen one at a time.
  select * into v_job from jobs where id = p_job_id for update;
  if not found then
    raise exception 'job % not found', p_job_id;
  end if;
  if v_job.status <> 'open' then
    raise exception 'job % is already booked', p_job_id;
  end if;
  if app_now() >= v_job.window_closes_at then
    raise exception 'offer window for job % is closed', p_job_id;
  end if;

  select * into v_pro from pros where id = p_pro_id;
  if not found then
    raise exception 'pro % not found', p_pro_id;
  end if;
  if not v_pro.verified then
    raise exception 'pro % is not verified', p_pro_id;
  end if;

  -- A second offer replaces the first. New row, not an overwrite: a tap on the
  -- old offer must fail rather than charge the customer a price they never saw.
  update offers set status = 'replaced'
  where job_id = p_job_id and pro_id = p_pro_id and status = 'live';

  insert into offers (job_id, pro_id, price_pence, created_at)
  values (p_job_id, p_pro_id, p_price_pence, app_now())
  returning id into v_offer_id;
  return v_offer_id;
end $$;

-- Records the moment the customer tapped, using the database clock (the client cannot
-- choose it). It takes no lock on the job, so it is never slowed down by a racing accept.
create function record_tap(p_offer_id uuid, p_customer_id uuid)
returns bigint
language sql security definer set search_path = public, pg_temp as $$
  insert into accept_taps (offer_id, customer_id, tapped_at)
  values (p_offer_id, p_customer_id, app_now())
  returning id
$$;

-- Turns a tap into a booking. Racing taps: the job row lock (FOR UPDATE) makes them
-- queue; the first commits the booking, the next one sees 'booked' and fails.
-- bookings.job_id UNIQUE is the backstop if any other code path ever skips the lock.
create function accept_offer(p_tap_id bigint)
returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_tap        accept_taps;
  v_job        jobs;
  v_offer      offers;
  v_booking_id uuid;
begin
  select * into v_tap from accept_taps where id = p_tap_id;
  if not found then
    raise exception 'tap % not found', p_tap_id;
  end if;

  select * into v_job from jobs
  where id = (select job_id from offers where id = v_tap.offer_id)
  for update;

  if v_job.customer_id <> v_tap.customer_id then
    raise exception 'tap % was not made by the customer who posted job %', p_tap_id, v_job.id;
  end if;
  if v_job.status <> 'open' then
    raise exception 'job % is already booked', v_job.id;
  end if;
  -- Late processing is fine; a late tap is not.
  if v_tap.tapped_at >= v_job.window_closes_at then
    raise exception 'tap % was recorded after the window closed', p_tap_id;
  end if;

  -- Read the offer only now, under the job lock, so a replace that just committed is seen.
  select * into v_offer from offers where id = v_tap.offer_id;
  if v_offer.status <> 'live' then
    raise exception 'offer % is no longer live (the Pro replaced it)', v_offer.id;
  end if;

  insert into bookings (job_id, offer_id, tap_id, customer_id, pro_id,
                        price_pence, commission_bps, created_at)
  values (v_job.id, v_offer.id, v_tap.id, v_job.customer_id, v_offer.pro_id,
          v_offer.price_pence, commission_bps_for(v_offer.price_pence), app_now())
  returning id into v_booking_id;

  update jobs set status = 'booked' where id = v_job.id;
  return v_booking_id;
end $$;
