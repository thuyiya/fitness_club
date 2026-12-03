-- Run ONCE on the production server, right after restoring a dump of a dev
-- database. Removes every account and everything people created (smoke-test
-- coaches, demo users whose password is in scripts/demo-users.mjs, their gyms,
-- plans, logs, chats, tokens), and keeps the reference catalog: foods, food
-- portions, nutrients, exercises, meals, activities, sport profiles, and the
-- system survey templates.
--
--   docker compose -f docker-compose.yml -f docker-compose.prod.yml exec -T postgres \
--     psql -U wellness -d wellness -v ON_ERROR_STOP=1 < sql/strip-dev-data.sql
--
-- Dry-run against the dev database on 2026-12-03: 37 users, 7 gyms; the
-- catalog (1.91M foods) was untouched.

BEGIN;

-- These reference users without ON DELETE CASCADE, so they must go first.
DELETE FROM plan_assignments;
DELETE FROM goals;
DELETE FROM teams;
DELETE FROM gyms;

-- Cascades to profiles, memberships, logs, plans, surveys answered/assigned,
-- notifications, refresh tokens, ...
DELETE FROM users;

-- Left behind with their user references nulled out; meaningless without them.
DELETE FROM messages;
DELETE FROM threads;
DELETE FROM audit_logs;

SELECT
  (SELECT count(*) FROM users) AS users_left,
  (SELECT count(*) FROM foods) AS foods,
  (SELECT count(*) FROM exercises) AS exercises,
  (SELECT count(*) FROM meals) AS meals;

COMMIT;
