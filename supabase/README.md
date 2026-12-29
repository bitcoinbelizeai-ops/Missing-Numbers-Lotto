# Database files

These are records of what is already on the live database. To rebuild a NEW, empty Supabase project, run them in this order in the SQL Editor:

1. `base-setup-2026-12-29.sql` (turn on the pg_cron extension first)
2. `push-alerts.sql`
3. `push-save-check.sql`
4. `hardening-2026-12-03.sql`
5. `alerts-language-2026-12-04.sql`
6. `alerts-flood-guard-2026-12-04.sql`
7. `talk.sql`
8. `security-fixes-2026-12-06.sql`
9. `signup-and-alert-confirm-2026-12-06.sql` (then switch on the "Before User Created" hook)
10. `lucky-drop.sql`
11. `guest-likes-2026-12-08.sql`
12. `limits-2026-12-12.sql`
13. `audit-fixes-2026-12-29.sql`

If an older file is ever run again on the live database, run number 13 again afterwards.
