-- 002_settings.sql
-- Settings, commission tiers, and the single source of "now".

create table settings (
  id                   boolean primary key default true check (id),  -- exactly one row
  offer_window_seconds int not null check (offer_window_seconds > 0),
  -- Only when true may a session override the clock with `set app.now = ...`.
  -- Off in production, so nobody can fake time to sneak in a late offer.
  allow_clock_override boolean not null default false
);
insert into settings (offer_window_seconds) values (120);

-- Commission by booking price. The tier with the highest min_price_pence <= price wins.
-- Adding a tier is one INSERT, e.g. insert into commission_tiers values (50000, 1000);
create table commission_tiers (
  min_price_pence bigint primary key check (min_price_pence >= 0),
  rate_bps        int not null check (rate_bps between 0 and 10000)  -- 1500 = 15%
);
insert into commission_tiers values (0, 1500);

-- The one overridable place time comes from. Every function calls app_now(), never now().
create function app_now() returns timestamptz
language sql stable as $$
  select case
           when (select allow_clock_override from settings)
           then coalesce(nullif(current_setting('app.now', true), '')::timestamptz, now())
           else now()
         end
$$;

create function commission_bps_for(p_price_pence bigint) returns int
language sql stable as $$
  select rate_bps
  from commission_tiers
  where min_price_pence <= p_price_pence
  order by min_price_pence desc
  limit 1
$$;
