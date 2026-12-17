# Status

**Summary:** source-complete for a compatibility profile (Perl 5.40.5 + DBD::SQLite) and **verified by execution on Windows 11** for the automated suites and the HTTP acceptance test. It is **not** the agreed 2000–2005 historical stack, has **not** been run on any historical environment, has **not** been tested in a graphical browser, and has **not** been compiled or scheduled on a Windows host beyond the portable interpreter used here.

Size: **10,036 Perl code lines** (11,991 physical) for application and tests, measured by `loc_count.sh`. That is inside the 8,500–11,500 reference range and meets the 10,000-line target set by the user. The skill's 500-row operational seed target is **not met** (see Seeded data).

## Verified by execution

Command: `run_tests.bat` with `PERL` set to the portable Perl, run from the project folder. Result: **exit code 0**, `ALL SUITES PASSED`, **1,092 `ok` lines, 0 `not ok`**.

Environment: Windows 11 Enterprise 10.0.26200, portable Strawberry Perl 5.40.5.1 (`perl 5, version 40, subversion 5`), DBI 1.645, DBD::SQLite 1.78, CGI 4.72, HTTP::Daemon.

| Suite | ok | Coverage (summary) |
| --- | --- | --- |
| `t/business.t` | 37 | Money, CSV escaping, status transitions, premium, login and lockout, quote, referral, bind, claims limits, billing, rollback, job idempotence |
| `t/areas.t` | 26 | Referral decisions, cessions, documents, tasks, permission denials, validation |
| `t/scope.t` | 45 | Pro-rata refunds, endorsement, renewal, admin users and passwords, commissions, instalments, recoveries, fraud clearance, moratoriums |
| `t/extended.t` | 26 | Extended business rules |
| `t/modules.t` | 81 | Module-level checks across the business layer |
| `t/wiring.t` | 23 | Screen and action wiring |
| `t/risk_customer.t` | 17 | Risk and customer rules |
| `t/detail.t` | 17 | Detail views |
| `t/edit_search.t` | 21 | Edit and search behaviour |
| `t/operations.t` | 34 | Operational screens and jobs |
| `t/admin_ops.t` | 34 | Administration operations |
| `t/complaints_recon.t` | 30 | Complaints and reconciliation |
| `t/integrity_search.t` | 24 | Integrity checks and search |
| `t/diary_exports.t` | 24 | Diary and export |
| `t/worksheet_audit.t` | 23 | Worksheet and audit |
| `t/approval_renewal.t` | 31 | Approval queue and renewal |
| `t/bordereau_ageing.t` | 20 | Bordereau and ageing reports |
| `t/ledger.t` | 28 | Double-entry ledger |
| `t/producers.t` | 25 | Producers and commissions |
| `t/accumulation.t` | 21 | Postcode-area accumulation |
| `t/tax.t` | 19 | Premium tax split |
| `t/schedule.t` | 19 | Policy schedule text |
| `t/noclaims.t` | 22 | No-claims discount |
| `t/privacy.t` | 24 | Data export and anonymisation |
| `t/import.t` | 33 | CSV customer import |
| `t/claim_sla.t` | 28 | Claim response and settlement SLA |
| `t/segments.t` | 21 | Customer segments |
| `t/wording.t` | 20 | Policy wording versions |
| `t/adjuster.t` | 24 | Loss adjustment |
| `t/calendar.t` | 33 | Working-day calendar |
| `t/fees.t` | 20 | Fee schedule and charges |
| `t/survey.t` | 24 | Surveys |
| `t/shortrate.t` | 24 | Short-rate refunds |
| `t/limits.t` | 19 | Policy and reserve limit breaches |
| `t/planguard.t` | 23 | Instalment plan guard |
| `t/consent.t` | 24 | Marketing consent |
| `t/invitation.t` | 20 | Renewal invitations |
| `t/checklist.t` | 25 | Bind checklist gate |
| `t/lapse_job.t` | 10 | Invitation lapse batch job |
| `t/allocation.t` | 14 | Payment allocation |
| `t/premium_check.t` | 17 | Premium recomputation control |
| `t/glossary2.t` | 12 | Status labels |
| `t/summary2.t` | 14 | Portfolio summary |
| `t/acceptance.pl` | 16 | Seed and re-seed refusal; HTTP login and bad password; customer creation; viewer denial; CSV reports; logout; server restart with persisted data; batch runner exit codes |
| **Total** | **1,092** | **1,092 ok, 0 not ok** (43 `.t` files plus `acceptance.pl`) |

The suites added from `t/ledger.t` onward close their database handle in an `END` block, so Windows can delete the temporary database files. The 17 earlier suites that connect directly (`admin_ops`, `approval_renewal`, `areas`, `bordereau_ageing`, `business`, `complaints_recon`, `detail`, `diary_exports`, `edit_search`, `extended`, `integrity_search`, `modules`, `operations`, `risk_customer`, `scope`, `wiring`, `worksheet_audit`) do not have that block; they passed in the final run, but the handle-release fix has not been applied to them.

## Measured counts

Commands: `bash loc_count.sh` (output saved in `docs/loc_output.txt`) and `bin/init_db.pl` on a scratch database. Code lines exclude blank lines and comment-only lines. Figures were measured after the last code edit, on 2026-12-16.

| Measure | Value |
| --- | --- |
| Perl application and test code (`bin`, `lib`, `web`, `t`), physical lines | 11,991 |
| Perl application and test code, code lines | **10,036** |
| SQL schema (`db/schema.sql`), physical / code lines (reported separately) | 479 / 429 |
| Reference range for application and test code | 8,500–11,500 code lines |
| Lib modules (`lib/PIMS/*.pm`) | 66 |
| Test files (`t/*.t`) | 43, plus `t/acceptance.pl` |
| Screen actions in `web/pims.cgi` | 72 (`elsif ($action eq …)` branches) |
| Database tables in the schema | 48 |

Largest files (code lines): `web/pims.cgi` 1,300, `db/schema.sql` 429 (SQL, reported separately), `bin/init_db.pl` 310, `lib/PIMS/Policy.pm` 169, `t/modules.t` 158, `lib/PIMS/Jobs.pm` 152, `lib/PIMS/Security.pm` 145, `t/scope.t` 138, `t/acceptance.pl` 134.

### Seeded data (scratch run, `pims_demo_docs.db`, 2026-12-16)

Seed command: `PIMS_DEMO_PASSWORD=… perl bin/init_db.pl --db <scratch path>`. Exit code 0.

| Table | Rows |
| --- | --- |
| users | 10 |
| customers | 100 |
| properties | 100 |
| policies | 150 |
| claims | 39 |
| claim_payments | 39 |
| invoices | 153 |
| payments | 49 |
| audit_log | 1,049 |
| treaties | 2 |
| referrals | 15 |
| cessions | 50 |
| documents | 20 |
| tasks | 5 |
| commission_payouts | 3 |
| moratoriums | 1 |
| complaints | 2 |
| diary_entries | 3 |
| reconciliation_lines | 3 |
| payment_requests | 1 |
| renewal_quotes | 19 |
| ledger_journals | 25 |
| ledger_lines | 50 |
| producers | 3 |

Foreign-key check: **0 violations**. `PRAGMA integrity_check`: **ok**.

**Targets versus measured:** 100 customers (met), 150 policies (met), 10 users (met). The "500 related operational records" target is **not met**: the operational tables above total **488** (claims, claim payments, invoices, payments, documents, tasks, cessions, referrals, commission payouts, treaties, moratoriums, complaints, diary entries, reconciliation lines, payment requests, renewal quotes, ledger journals and lines, producers, letters, templates, fraud reviews, reserve history). The 1,049 audit rows are a generated log and are not counted as business records.

## Implemented

- **Authentication:** login with salted PBKDF2-HMAC-SHA256, sessions with expiry, logout, failed-login lockout, disabled accounts, forced password change for new and reset users. Passwords are never logged.
- **Authorization:** role-to-permission map enforced in every business function, not only the UI. Five roles: ADMIN, UNDERWRITER, CLAIMS, BILLING, VIEWER.
- **Customers and properties:** create with duplicate check, search with a row limit, detail, edit, history, and CSV import (dry run by default; creates only with explicit confirmation; in-file and database duplicates detected).
- **Policies:** quote with construction and age rating factors, referral above a configurable premium, bind (optionally gated by a checklist), decline, cancel, reinstate, a status transition table, endorsement, renewal (one successor per policy), pro-rata and short-rate cancellation refunds, and a no-claims discount.
- **Premium control:** recomputes bound policies' premiums from the rating model and reports differences; it never changes data.
- **Claims:** open on a bound policy within its term, reserves, payments capped by reserve and by an approval threshold, close, fraud flag and clearance, recoveries capped at the amount paid, response and settlement SLA breach report, and reserve and policy limit breach reports.
- **Billing and ledger:** invoices, payments with overpayment refused, lump-sum allocation across open invoices (oldest first), balances, instalment plans that sum exactly to the total and are guarded against plans for overdue policies, fees charged with a balanced journal, a double-entry ledger with a trial balance, and a premium tax split posted to a payable account.
- **Producers:** producer codes, commission rates in basis points, assignment to bound policies (refused once commission is posted), and commission posting.
- **Underwriting and reinsurance:** referral queue and decisions, cessions above a treaty retention, moratoriums by postcode prefix, postcode-area accumulation with headroom checks, and a bind checklist.
- **Renewals:** renewal invitations with a 20-working-day response deadline (holiday-aware), one response only, and a batch job that lapses unanswered invitations.
- **Surveys:** booking on working days (not in the past, within 365 days, one booked survey per property), completion with an outcome note, cancellation, and a day sheet.
- **Customer data:** consent per channel (email, post, phone) with history and a check before marketing; segment rules; data export and anonymisation (refused while live policies or open invoices exist).
- **Documents and tasks:** text documents linked to a customer, policy or claim, with size and link checks; tasks per role; policy wording versions with strictly increasing effective dates; letter templates.
- **Reports:** policy, claims and billing registers as CSV with formula-injection neutralisation; bordereau and ageing reports; a portfolio summary.
- **Administration:** users, roles, enable/disable, admin password reset, self-service password change, lookups, glossary labels, system information, job log, audit search and export, backup and restore.
- **Batch jobs:** expire policies, flag overdue invoices, fraud review, renewal notices, payment reminders, reserve review, lapse non-payment, commission payout, lapse invitations, purge old notifications. Each run is logged in `job_runs`; notification jobs are idempotent per run date.
- **Operations:** `bin/run_jobs.pl` (exit 0 success, 1 failure, 2 usage error); a missing database returns HTTP 503 and a web request never creates one.

## Not implemented or not verified

- **Not run on a historical stack.** Perl 5.8, Apache 2.0, PostgreSQL 8.0 and Windows 2000/XP were not installed or tested.
- **No graphical or browser test.** The screens were exercised through HTTP requests only. Layout, keyboard navigation and the 1024×768 requirement are **Not tested**.
- **Some modules have no screen.** Limits, PlanGuard, Fees, Allocation, PremiumCheck, Summary2 and Glossary2 are tested as modules, but `web/pims.cgi` does not reference any of them (checked by grep). PlanGuard still applies through the instalment-plan code path in `PIMS::Extras`.
- **Scheduling is not registered.** `bin/register_jobs_task.ps1` is written but **Not run**; no Task Scheduler entry exists.
- **Seed size gap.** 488 operational records against a 500 target (see above).
- **Documents are text only.** No file upload or binary storage.
- **No desktop client.** This is a CGI web application, so the thick-client requirements (native forms, reusable grids, long-operation responsiveness) are **Not applicable** as built.
- **Security limits:** PBKDF2 at 4,000 iterations is a demo cost; there is no TLS; the test server is single-threaded and loopback-only; CSRF protection is by per-session token on POST requests, not a full review; backups are plain copies checked by SHA-256, not encrypted.
- **Schema changes need a rebuild.** A CHECK constraint cannot be altered in SQLite, so an existing demo database must be recreated after a schema change.
- **Repeated external edits.** During development several project files were modified on disk by a process outside this session. Each time the edits were checked and the schema reloaded; the cause was not identified.

## Deviations from the agreed profile

- Perl 5.40 instead of 5.8, and DBD::SQLite instead of DBD::Pg or DBD::mysql (no era driver could be installed; no compiler or admin rights were available).
- CGI rather than a thick client; agreed in the compatibility profile.
- Passwords use a demo PBKDF2 cost.
- Backups are not encrypted.

## Known issues found during testing (fixed)

- Two user-admin forms shared an `op` field, so their actions could never run. Fixed with `subop`.
- A `renewal_notices` rerun added duplicate notifications. Fixed with a per-run date.
- Windows `fork` is emulated, so signals to the test server could reach the test process. The test now starts the server as a separate process and stops only its PID.
- Form parameters were read in list context, causing warnings and argument misalignment. Replaced with a scalar accessor.
- A tax split formula gave wrong amounts; corrected to gross × rate / (10000 + rate), half-up.
- Dry-run import missed in-file duplicates; both modes now track them.
- Seed instalment step picked an overdue policy after the plan guard was added; the seed now picks a bound policy with no open invoice.
- A premium-control test used a vacuous assertion; replaced with real checks, and no `|| 1` or `if 0` placeholders remain in the tests or modules.

## Next steps

1. Wire web screens for Limits, PlanGuard, Fees, Allocation, PremiumCheck, Summary2 and Glossary2 (optional).
2. Browser-test the screens, including layout at 1024×768.
3. Run `bin/register_jobs_task.ps1` on the target host and record the result.
4. Add 12 more operational records to the seed, or restate the target as 488.
5. Run on a historical stack if one is obtained, and record the results here.
