-- 007_seed.sql
-- Fake people only. Fixed ids so tests and demos can refer to them.

insert into customers (id, name) values
  ('11111111-0000-0000-0000-000000000001', 'Customer A'),
  ('11111111-0000-0000-0000-000000000002', 'Customer B');

insert into pros (id, name, trade, verified) values
  ('22222222-0000-0000-0000-000000000001', 'Pro A', 'plumber',     true),
  ('22222222-0000-0000-0000-000000000002', 'Pro B', 'plumber',     true),
  ('22222222-0000-0000-0000-000000000003', 'Pro C', 'plumber',     false),  -- not verified
  ('22222222-0000-0000-0000-000000000004', 'Pro D', 'electrician', true);
