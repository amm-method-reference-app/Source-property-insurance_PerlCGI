# Property Insurance Management Demo (Perl CGI, SQLite compatibility profile)

**Read first:** [docs/STATUS.md](docs/STATUS.md) lists what has been run, what has been verified by execution, and what has not been done. This is a **synthetic, non-production training system** with only synthetic data.

## What it is

A fictional property-insurance management application: customers and properties, policy quote/referral/bind/endorse/renew/cancel, claims with reserves and payments, billing with instalment plans, a double-entry ledger, producers and commissions, reinsurance cessions, underwriting checks, documents and tasks, CSV reports, batch jobs, and administration with audit.

## What it is not

- It is **not** the 2000–2005 Perl 5.8 + PostgreSQL stack. It runs on **Perl 5.40.5 with DBI and DBD::SQLite 1.78** (a compatibility profile agreed with the user). Nothing has been executed on a historical environment.
- It has **no desktop thick client**. The user interface is a CGI application in a browser.
- It is **not** production software. Passwords use PBKDF2 with 4,000 iterations, a demo cost, and there is no TLS.

## Quick start (Windows, portable Perl)

Set `PERL` to a Perl 5.40 interpreter with DBI and DBD::SQLite installed. The verified setup used the portable Strawberry Perl 5.40.5.1 build.

```powershell
# 1. Create and seed the demo database (refuses non-demo paths and existing data)
$env:PIMS_DEMO_PASSWORD = 'choose-a-demo-password'
& $env:PERL bin\init_db.pl --db data\pims_demo.db

# 2. Run all tests (temp databases only; demo data is never touched)
.\run_tests.bat

# 3. Run the batch jobs for a date
& $env:PERL bin\run_jobs.pl --date 2026-12-16
```

To use the web screens, serve `web\pims.cgi` with a CGI-capable web server bound to loopback (for example `t\serve.pl`, a test-only server), then open `http://127.0.0.1:<port>/pims.cgi`. Demo users are `admin`, `underw`, `claims`, `billing`, `viewer`, and `staff1`–`staff5`; each uses the password you set in `PIMS_DEMO_PASSWORD`. No password is stored in the project.

`bin/register_jobs_task.ps1` is written to register the batch runner with Windows Task Scheduler. **It has not been executed.**

## Configuration

`config/pims.conf` holds non-secret settings (database path, session and lockout limits, referral and approval thresholds, premium tax rate). Each key can be overridden by an environment variable `PIMS_<KEY>`. Relative paths are resolved against the project folder.

## Database notes

- `db/schema.sql` defines **48 tables**. A CHECK constraint cannot be altered in place in SQLite, so **an existing demo database created before the latest schema change must be rebuilt** (`bin/init_db.pl --reset CONFIRM-DELETE-DEMO`); it cannot be migrated in place.
- Every seed, reset and restore tool refuses a database without the demo marker, refuses to seed a non-empty target, and requires a typed phrase before deleting anything.

## Layout

| Path | Contents |
| --- | --- |
| `db/schema.sql` | SQLite schema: 48 tables, constraints, indexes |
| `lib/PIMS/*.pm` | 66 business modules (see architecture in STATUS.md) |
| `web/pims.cgi` | CGI front controller and 72 screen actions |
| `bin/init_db.pl` | Creates and seeds the demo database with guards |
| `bin/run_jobs.pl` | Batch job runner with exit codes for scheduling |
| `bin/backup.pl` | Backup (plain file copy, SHA-256 recorded) and restore with a typed phrase; not encrypted |
| `bin/register_jobs_task.ps1` | Task Scheduler registration (not executed) |
| `t/*.t`, `t/acceptance.pl` | 43 automated test files and the HTTP acceptance test |
| `t/serve.pl` | Test-only loopback HTTP server |
| `loc_count.sh` | Reproducible line-count script |

## Documentation

- [docs/STATUS.md](docs/STATUS.md): verification results, measured size, gaps and deviations
- [docs/project-summary.html](docs/project-summary.html): one-page summary with figures
- [docs/token-usage-and-time.html](docs/token-usage-and-time.html): session usage evidence (context snapshot only)
