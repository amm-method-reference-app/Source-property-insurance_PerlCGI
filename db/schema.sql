-- Property-insurance demo schema (SQLite compatibility profile).
-- Synthetic data only. Money is stored as integer cents (no floating point).
PRAGMA foreign_keys = ON;

CREATE TABLE IF NOT EXISTS users (
  user_id         INTEGER PRIMARY KEY AUTOINCREMENT,
  username        TEXT    NOT NULL UNIQUE,
  full_name       TEXT    NOT NULL,
  role            TEXT    NOT NULL CHECK (role IN ('ADMIN','UNDERWRITER','CLAIMS','BILLING','VIEWER')),
  password_salt   TEXT    NOT NULL,
  password_hash   TEXT    NOT NULL,
  active          INTEGER NOT NULL DEFAULT 1 CHECK (active IN (0,1)),
  must_change_password INTEGER NOT NULL DEFAULT 0 CHECK (must_change_password IN (0,1)),
  failed_logins   INTEGER NOT NULL DEFAULT 0,
  locked_until    TEXT,
  created_at      TEXT    NOT NULL DEFAULT (datetime('now'))
);

CREATE TABLE IF NOT EXISTS sessions (
  session_id   TEXT    PRIMARY KEY,
  user_id      INTEGER NOT NULL REFERENCES users(user_id),
  created_at   TEXT    NOT NULL,
  expires_at   TEXT    NOT NULL,
  csrf_token   TEXT    NOT NULL DEFAULT ''
);

CREATE TABLE IF NOT EXISTS customers (
  customer_id  INTEGER PRIMARY KEY AUTOINCREMENT,
  last_name    TEXT    NOT NULL CHECK (length(trim(last_name)) > 0),
  first_name   TEXT    NOT NULL,
  email        TEXT,
  phone        TEXT,
  created_at   TEXT    NOT NULL DEFAULT (datetime('now')),
  UNIQUE (last_name, first_name, email)
);

CREATE TABLE IF NOT EXISTS properties (
  property_id   INTEGER PRIMARY KEY AUTOINCREMENT,
  customer_id   INTEGER NOT NULL REFERENCES customers(customer_id),
  address       TEXT    NOT NULL,
  city          TEXT    NOT NULL,
  postcode      TEXT    NOT NULL,
  construction  TEXT    NOT NULL CHECK (construction IN ('MASONRY','FRAME','STEEL')),
  year_built    INTEGER NOT NULL CHECK (year_built BETWEEN 1800 AND 2100),
  replacement_value_cents INTEGER NOT NULL CHECK (replacement_value_cents > 0),
  flood_zone    TEXT    NOT NULL DEFAULT 'LOW' CHECK (flood_zone IN ('LOW','MEDIUM','HIGH')),
  alarm         INTEGER NOT NULL DEFAULT 0 CHECK (alarm IN (0,1)),
  roof_year     INTEGER NOT NULL DEFAULT 2000 CHECK (roof_year BETWEEN 1800 AND 2100)
);

CREATE TABLE IF NOT EXISTS policies (
  policy_id      INTEGER PRIMARY KEY AUTOINCREMENT,
  policy_no      TEXT    NOT NULL UNIQUE,
  customer_id    INTEGER NOT NULL REFERENCES customers(customer_id),
  property_id    INTEGER NOT NULL REFERENCES properties(property_id),
  status         TEXT    NOT NULL CHECK (status IN ('QUOTED','REFERRED','BOUND','CANCELLED','EXPIRED','DECLINED','LAPSED')),
  sum_insured_cents INTEGER NOT NULL CHECK (sum_insured_cents > 0),
  premium_cents  INTEGER NOT NULL CHECK (premium_cents >= 0),
  deductible_cents INTEGER NOT NULL CHECK (deductible_cents >= 0),
  start_date     TEXT    NOT NULL,
  end_date       TEXT    NOT NULL,
  created_at     TEXT    NOT NULL DEFAULT (datetime('now')),
  renewed_from   INTEGER REFERENCES policies(policy_id),
  risk_score     INTEGER NOT NULL DEFAULT 0 CHECK (risk_score >= 0),
  grace_until    TEXT,
  CHECK (end_date > start_date)
);
CREATE INDEX IF NOT EXISTS ix_policies_customer ON policies(customer_id);
CREATE INDEX IF NOT EXISTS ix_policies_status ON policies(status);

CREATE TABLE IF NOT EXISTS claims (
  claim_id       INTEGER PRIMARY KEY AUTOINCREMENT,
  claim_no       TEXT    NOT NULL UNIQUE,
  policy_id      INTEGER NOT NULL REFERENCES policies(policy_id),
  loss_date      TEXT    NOT NULL,
  description    TEXT    NOT NULL,
  status         TEXT    NOT NULL CHECK (status IN ('OPEN','CLOSED')),
  reserve_cents  INTEGER NOT NULL DEFAULT 0 CHECK (reserve_cents >= 0),
  paid_cents     INTEGER NOT NULL DEFAULT 0 CHECK (paid_cents >= 0),
  fraud_flag     INTEGER NOT NULL DEFAULT 0 CHECK (fraud_flag IN (0,1)),
  settlement_cents INTEGER CHECK (settlement_cents IS NULL OR settlement_cents >= 0),
  settled_at     TEXT,
  subro_status   TEXT    NOT NULL DEFAULT 'NONE' CHECK (subro_status IN ('NONE','OPEN','PURSUING','RECOVERED','WRITTEN_OFF')),
  created_at     TEXT    NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS ix_claims_policy ON claims(policy_id);

CREATE TABLE IF NOT EXISTS claim_payments (
  payment_id     INTEGER PRIMARY KEY AUTOINCREMENT,
  claim_id       INTEGER NOT NULL REFERENCES claims(claim_id),
  amount_cents   INTEGER NOT NULL CHECK (amount_cents > 0),
  paid_at        TEXT    NOT NULL DEFAULT (datetime('now')),
  paid_by        INTEGER NOT NULL REFERENCES users(user_id)
);

CREATE TABLE IF NOT EXISTS invoices (
  invoice_id     INTEGER PRIMARY KEY AUTOINCREMENT,
  policy_id      INTEGER NOT NULL REFERENCES policies(policy_id),
  amount_cents   INTEGER NOT NULL CHECK (amount_cents > 0),
  due_date       TEXT    NOT NULL,
  status         TEXT    NOT NULL CHECK (status IN ('OPEN','PAID')) DEFAULT 'OPEN'
);

CREATE TABLE IF NOT EXISTS payments (
  payment_id     INTEGER PRIMARY KEY AUTOINCREMENT,
  invoice_id     INTEGER NOT NULL REFERENCES invoices(invoice_id),
  amount_cents   INTEGER NOT NULL CHECK (amount_cents > 0),
  received_at    TEXT    NOT NULL DEFAULT (datetime('now')),
  entered_by     INTEGER NOT NULL REFERENCES users(user_id)
);

CREATE TABLE IF NOT EXISTS audit_log (
  audit_id       INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id        INTEGER,
  action         TEXT    NOT NULL,
  entity         TEXT    NOT NULL,
  entity_id      TEXT,
  outcome        TEXT    NOT NULL CHECK (outcome IN ('OK','DENIED','FAILED')),
  logged_at      TEXT    NOT NULL DEFAULT (datetime('now'))
);

CREATE TABLE IF NOT EXISTS referrals (
  referral_id    INTEGER PRIMARY KEY AUTOINCREMENT,
  policy_id      INTEGER NOT NULL UNIQUE REFERENCES policies(policy_id),
  reason         TEXT    NOT NULL,
  decision       TEXT    CHECK (decision IN ('APPROVED','DECLINED')),
  decided_by     INTEGER REFERENCES users(user_id),
  decided_at     TEXT
);

CREATE TABLE IF NOT EXISTS treaties (
  treaty_id      INTEGER PRIMARY KEY AUTOINCREMENT,
  reinsurer      TEXT    NOT NULL,
  share_bp       INTEGER NOT NULL CHECK (share_bp BETWEEN 1 AND 10000),
  retention_cents INTEGER NOT NULL CHECK (retention_cents >= 0),
  active         INTEGER NOT NULL DEFAULT 1 CHECK (active IN (0,1))
);

CREATE TABLE IF NOT EXISTS cessions (
  cession_id     INTEGER PRIMARY KEY AUTOINCREMENT,
  policy_id      INTEGER NOT NULL REFERENCES policies(policy_id),
  treaty_id      INTEGER NOT NULL REFERENCES treaties(treaty_id),
  ceded_cents    INTEGER NOT NULL CHECK (ceded_cents >= 0),
  UNIQUE (policy_id, treaty_id)
);

CREATE TABLE IF NOT EXISTS documents (
  document_id    INTEGER PRIMARY KEY AUTOINCREMENT,
  entity         TEXT    NOT NULL CHECK (entity IN ('CUSTOMER','POLICY','CLAIM')),
  entity_id      INTEGER NOT NULL,
  title          TEXT    NOT NULL,
  content        TEXT    NOT NULL,
  uploaded_by    INTEGER NOT NULL REFERENCES users(user_id),
  uploaded_at    TEXT    NOT NULL DEFAULT (datetime('now'))
);

CREATE TABLE IF NOT EXISTS tasks (
  task_id        INTEGER PRIMARY KEY AUTOINCREMENT,
  title          TEXT    NOT NULL,
  assigned_role  TEXT    NOT NULL CHECK (assigned_role IN ('ADMIN','UNDERWRITER','CLAIMS','BILLING','VIEWER')),
  due_date       TEXT    NOT NULL,
  status         TEXT    NOT NULL DEFAULT 'OPEN' CHECK (status IN ('OPEN','DONE'))
);

CREATE TABLE IF NOT EXISTS commissions (
  commission_id  INTEGER PRIMARY KEY AUTOINCREMENT,
  policy_id      INTEGER NOT NULL UNIQUE REFERENCES policies(policy_id),
  broker         TEXT    NOT NULL,
  rate_bp        INTEGER NOT NULL CHECK (rate_bp BETWEEN 0 AND 3000),
  amount_cents   INTEGER NOT NULL CHECK (amount_cents >= 0)
);

CREATE TABLE IF NOT EXISTS refunds (
  refund_id      INTEGER PRIMARY KEY AUTOINCREMENT,
  policy_id      INTEGER NOT NULL REFERENCES policies(policy_id),
  amount_cents   INTEGER NOT NULL CHECK (amount_cents > 0),
  reason         TEXT    NOT NULL,
  status         TEXT    NOT NULL DEFAULT 'PENDING' CHECK (status IN ('PENDING','APPROVED')),
  requested_by   INTEGER REFERENCES users(user_id),
  approved_by    INTEGER REFERENCES users(user_id),
  created_at     TEXT    NOT NULL DEFAULT (datetime('now'))
);

CREATE TABLE IF NOT EXISTS recoveries (
  recovery_id    INTEGER PRIMARY KEY AUTOINCREMENT,
  claim_id       INTEGER NOT NULL REFERENCES claims(claim_id),
  source         TEXT    NOT NULL CHECK (source IN ('SUBROGATION','SALVAGE')),
  amount_cents   INTEGER NOT NULL CHECK (amount_cents > 0),
  received_by    INTEGER NOT NULL REFERENCES users(user_id),
  received_at    TEXT    NOT NULL DEFAULT (datetime('now'))
);

CREATE TABLE IF NOT EXISTS moratoriums (
  moratorium_id  INTEGER PRIMARY KEY AUTOINCREMENT,
  postcode_prefix TEXT   NOT NULL UNIQUE,
  reason         TEXT    NOT NULL,
  active         INTEGER NOT NULL DEFAULT 1 CHECK (active IN (0,1))
);

CREATE TABLE IF NOT EXISTS notifications (
  notification_id INTEGER PRIMARY KEY AUTOINCREMENT,
  user_role      TEXT    NOT NULL CHECK (user_role IN ('ADMIN','UNDERWRITER','CLAIMS','BILLING','VIEWER')),
  message        TEXT    NOT NULL,
  created_at     TEXT    NOT NULL DEFAULT (datetime('now')),
  run_date       TEXT    NOT NULL,
  read_flag      INTEGER NOT NULL DEFAULT 0 CHECK (read_flag IN (0,1))
);

CREATE TABLE IF NOT EXISTS lookups (
  category       TEXT    NOT NULL,
  code           TEXT    NOT NULL,
  label          TEXT    NOT NULL,
  PRIMARY KEY (category, code)
);

CREATE TABLE IF NOT EXISTS rating_factors (
  factor_type    TEXT    NOT NULL CHECK (factor_type IN ('BASE_RATE_BP','CONSTRUCTION_PCT','AGE_PCT')),
  factor_key     TEXT    NOT NULL,
  min_value      INTEGER NOT NULL DEFAULT 0,
  max_value      INTEGER,
  value          INTEGER NOT NULL CHECK (value > 0),
  PRIMARY KEY (factor_type, factor_key, min_value)
);

CREATE TABLE IF NOT EXISTS policy_history (
  history_id     INTEGER PRIMARY KEY AUTOINCREMENT,
  policy_id      INTEGER NOT NULL REFERENCES policies(policy_id),
  from_status    TEXT,
  to_status      TEXT    NOT NULL,
  action         TEXT    NOT NULL,
  user_id        INTEGER REFERENCES users(user_id),
  changed_at     TEXT    NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS ix_history_policy ON policy_history(policy_id);

CREATE TABLE IF NOT EXISTS claim_activity (
  activity_id   INTEGER PRIMARY KEY AUTOINCREMENT,
  claim_id      INTEGER NOT NULL REFERENCES claims(claim_id),
  assigned_to   INTEGER REFERENCES users(user_id),
  note          TEXT    NOT NULL,
  user_id       INTEGER REFERENCES users(user_id),
  created_at    TEXT    NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS ix_activity_claim ON claim_activity(claim_id);

CREATE TABLE IF NOT EXISTS reserve_history (
  history_id     INTEGER PRIMARY KEY AUTOINCREMENT,
  claim_id       INTEGER NOT NULL REFERENCES claims(claim_id),
  old_cents      INTEGER NOT NULL,
  new_cents      INTEGER NOT NULL,
  reason         TEXT    NOT NULL,
  user_id        INTEGER REFERENCES users(user_id),
  changed_at     TEXT    NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS ix_reserve_hist_claim ON reserve_history(claim_id);

CREATE TABLE IF NOT EXISTS fraud_reviews (
  review_id      INTEGER PRIMARY KEY AUTOINCREMENT,
  claim_id       INTEGER NOT NULL UNIQUE REFERENCES claims(claim_id),
  status         TEXT    NOT NULL DEFAULT 'OPEN' CHECK (status IN ('OPEN','CLEARED','CONFIRMED')),
  opened_by      INTEGER REFERENCES users(user_id),
  decided_by     INTEGER REFERENCES users(user_id),
  note           TEXT    NOT NULL,
  opened_at      TEXT    NOT NULL DEFAULT (datetime('now')),
  decided_at     TEXT
);

CREATE TABLE IF NOT EXISTS templates (
  template_id    INTEGER PRIMARY KEY AUTOINCREMENT,
  code           TEXT    NOT NULL UNIQUE CHECK (code GLOB '[A-Z][A-Z0-9_]*'),
  title          TEXT    NOT NULL,
  body           TEXT    NOT NULL
);

CREATE TABLE IF NOT EXISTS letters (
  letter_id      INTEGER PRIMARY KEY AUTOINCREMENT,
  customer_id    INTEGER NOT NULL REFERENCES customers(customer_id),
  template_code  TEXT    NOT NULL,
  body           TEXT    NOT NULL,
  created_by     INTEGER REFERENCES users(user_id),
  created_at     TEXT    NOT NULL DEFAULT (datetime('now'))
);

CREATE TABLE IF NOT EXISTS commission_payouts (
  payout_id      INTEGER PRIMARY KEY AUTOINCREMENT,
  run_date       TEXT    NOT NULL,
  broker         TEXT    NOT NULL,
  policy_count   INTEGER NOT NULL CHECK (policy_count >= 0),
  total_cents    INTEGER NOT NULL CHECK (total_cents >= 0),
  UNIQUE (run_date, broker)
);

CREATE TABLE IF NOT EXISTS login_log (
  log_id         INTEGER PRIMARY KEY AUTOINCREMENT,
  username       TEXT    NOT NULL,
  outcome        TEXT    NOT NULL CHECK (outcome IN ('OK','BAD_PASSWORD','LOCKED','DISABLED','UNKNOWN_USER')),
  logged_at      TEXT    NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS ix_login_log_user ON login_log(username);

CREATE TABLE IF NOT EXISTS password_history (
  history_id     INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id        INTEGER NOT NULL REFERENCES users(user_id),
  password_salt  TEXT    NOT NULL,
  password_hash  TEXT    NOT NULL,
  created_at     TEXT    NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS ix_pwhist_user ON password_history(user_id);

CREATE TABLE IF NOT EXISTS backups (
  backup_id      INTEGER PRIMARY KEY AUTOINCREMENT,
  file_path      TEXT    NOT NULL,
  sha256         TEXT    NOT NULL,
  size_bytes     INTEGER NOT NULL CHECK (size_bytes >= 0),
  table_count    INTEGER NOT NULL CHECK (table_count >= 0),
  verified       INTEGER NOT NULL DEFAULT 0 CHECK (verified IN (0,1)),
  created_at     TEXT    NOT NULL DEFAULT (datetime('now'))
);

CREATE TABLE IF NOT EXISTS pims_meta (
  key            TEXT    PRIMARY KEY,
  value          TEXT    NOT NULL
);

CREATE TABLE IF NOT EXISTS job_runs (
  job_run_id     INTEGER PRIMARY KEY AUTOINCREMENT,
  job_name       TEXT    NOT NULL,
  started_at     TEXT    NOT NULL,
  finished_at    TEXT,
  status         TEXT    NOT NULL CHECK (status IN ('RUNNING','OK','FAILED')),
  detail         TEXT
);

CREATE TABLE IF NOT EXISTS complaints (
  complaint_id   INTEGER PRIMARY KEY AUTOINCREMENT,
  customer_id    INTEGER NOT NULL REFERENCES customers(customer_id),
  policy_id      INTEGER REFERENCES policies(policy_id),
  summary        TEXT    NOT NULL CHECK (length(summary) BETWEEN 1 AND 500),
  status         TEXT    NOT NULL DEFAULT 'OPEN' CHECK (status IN ('OPEN','RESOLVED','UPHELD','REJECTED')),
  received_on    TEXT    NOT NULL,
  due_on         TEXT    NOT NULL,
  resolved_on    TEXT,
  owner_user_id  INTEGER REFERENCES users(user_id),
  created_at     TEXT    NOT NULL DEFAULT (datetime('now')),
  CHECK (due_on >= received_on)
);
CREATE INDEX IF NOT EXISTS ix_complaints_status ON complaints(status, due_on);

CREATE TABLE IF NOT EXISTS reconciliation_lines (
  line_id        INTEGER PRIMARY KEY AUTOINCREMENT,
  batch_ref      TEXT    NOT NULL,
  line_no        INTEGER NOT NULL CHECK (line_no > 0),
  policy_no      TEXT    NOT NULL,
  amount_cents   INTEGER NOT NULL CHECK (amount_cents > 0),
  value_date     TEXT    NOT NULL,
  match_status   TEXT    NOT NULL CHECK (match_status IN ('MATCHED','UNMATCHED','AMOUNT_MISMATCH','NO_OPEN_INVOICE')),
  invoice_id     INTEGER REFERENCES invoices(invoice_id),
  payment_id     INTEGER REFERENCES payments(payment_id),
  UNIQUE (batch_ref, line_no)
);

CREATE TABLE IF NOT EXISTS diary_entries (
  diary_id       INTEGER PRIMARY KEY AUTOINCREMENT,
  owner_user_id  INTEGER NOT NULL REFERENCES users(user_id),
  entity         TEXT    NOT NULL CHECK (entity IN ('CUSTOMER','POLICY','CLAIM','COMPLAINT')),
  entity_id      INTEGER NOT NULL,
  follow_up_on   TEXT    NOT NULL,
  note           TEXT    NOT NULL CHECK (length(note) BETWEEN 1 AND 300),
  status         TEXT    NOT NULL DEFAULT 'OPEN' CHECK (status IN ('OPEN','DONE')),
  created_at     TEXT    NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS ix_diary_owner ON diary_entries(owner_user_id, status, follow_up_on);

CREATE TABLE IF NOT EXISTS payment_requests (
  request_id     INTEGER PRIMARY KEY AUTOINCREMENT,
  claim_id       INTEGER NOT NULL REFERENCES claims(claim_id),
  amount_cents   INTEGER NOT NULL CHECK (amount_cents > 0),
  reason         TEXT    NOT NULL CHECK (length(reason) BETWEEN 1 AND 300),
  status         TEXT    NOT NULL DEFAULT 'PENDING' CHECK (status IN ('PENDING','APPROVED','REJECTED')),
  requested_by   INTEGER NOT NULL REFERENCES users(user_id),
  decided_by     INTEGER REFERENCES users(user_id),
  decision_note  TEXT,
  requested_at   TEXT    NOT NULL DEFAULT (datetime('now')),
  decided_at     TEXT
);
CREATE INDEX IF NOT EXISTS ix_payreq_status ON payment_requests(status);

CREATE TABLE IF NOT EXISTS renewal_quotes (
  quote_id       INTEGER PRIMARY KEY AUTOINCREMENT,
  policy_id      INTEGER NOT NULL UNIQUE REFERENCES policies(policy_id),
  premium_cents  INTEGER NOT NULL CHECK (premium_cents >= 1),
  risk_band      TEXT    NOT NULL CHECK (risk_band IN ('LOW','MEDIUM','HIGH')),
  priced_on      TEXT    NOT NULL
);

CREATE TABLE IF NOT EXISTS ledger_journals (
  journal_id     INTEGER PRIMARY KEY AUTOINCREMENT,
  journal_ref    TEXT    NOT NULL UNIQUE,
  description    TEXT    NOT NULL,
  posted_on      TEXT    NOT NULL,
  user_id        INTEGER REFERENCES users(user_id)
);

CREATE TABLE IF NOT EXISTS ledger_lines (
  line_id        INTEGER PRIMARY KEY AUTOINCREMENT,
  journal_id     INTEGER NOT NULL REFERENCES ledger_journals(journal_id),
  account        TEXT    NOT NULL CHECK (account IN ('CASH','RECEIVABLE','PREMIUM_INCOME','CLAIMS_EXPENSE','REFUNDS_PAYABLE','COMMISSION_EXPENSE','PREMIUM_TAX_PAYABLE','FEE_INCOME')),
  debit_cents    INTEGER NOT NULL DEFAULT 0 CHECK (debit_cents >= 0),
  credit_cents   INTEGER NOT NULL DEFAULT 0 CHECK (credit_cents >= 0),
  CHECK ((debit_cents = 0) <> (credit_cents = 0))
);
CREATE INDEX IF NOT EXISTS ix_ledger_lines_journal ON ledger_lines(journal_id);
CREATE INDEX IF NOT EXISTS ix_ledger_lines_account ON ledger_lines(account);

CREATE TABLE IF NOT EXISTS producers (
  producer_id    INTEGER PRIMARY KEY AUTOINCREMENT,
  producer_code  TEXT    NOT NULL UNIQUE CHECK (length(producer_code) BETWEEN 3 AND 12),
  agency_name    TEXT    NOT NULL CHECK (length(agency_name) BETWEEN 2 AND 80),
  commission_bp  INTEGER NOT NULL CHECK (commission_bp BETWEEN 0 AND 3000),
  active         INTEGER NOT NULL DEFAULT 1 CHECK (active IN (0,1))
);

CREATE TABLE IF NOT EXISTS policy_producers (
  policy_id      INTEGER PRIMARY KEY REFERENCES policies(policy_id),
  producer_id    INTEGER NOT NULL REFERENCES producers(producer_id),
  assigned_at    TEXT    NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS ix_policy_producers_producer ON policy_producers(producer_id);

CREATE TABLE IF NOT EXISTS wordings (
  wording_id     INTEGER PRIMARY KEY AUTOINCREMENT,
  product        TEXT    NOT NULL CHECK (product IN ('HOME_BUILDINGS','HOME_CONTENTS','COMMERCIAL_PROPERTY')),
  version        INTEGER NOT NULL CHECK (version >= 1),
  effective_on   TEXT    NOT NULL,
  title          TEXT    NOT NULL,
  UNIQUE (product, version),
  UNIQUE (product, effective_on)
);

CREATE TABLE IF NOT EXISTS surveys (
  survey_id      INTEGER PRIMARY KEY AUTOINCREMENT,
  property_id    INTEGER NOT NULL REFERENCES properties(property_id),
  survey_on      TEXT    NOT NULL,
  surveyor       TEXT    NOT NULL CHECK (length(trim(surveyor)) > 0),
  status         TEXT    NOT NULL DEFAULT 'BOOKED' CHECK (status IN ('BOOKED','COMPLETED','CANCELLED')),
  outcome_note   TEXT,
  booked_by      INTEGER NOT NULL REFERENCES users(user_id),
  booked_at      TEXT    NOT NULL DEFAULT (datetime('now'))
);
CREATE INDEX IF NOT EXISTS ix_surveys_property ON surveys(property_id, status);

CREATE TABLE IF NOT EXISTS consents (
  consent_id     INTEGER PRIMARY KEY AUTOINCREMENT,
  customer_id    INTEGER NOT NULL REFERENCES customers(customer_id),
  channel        TEXT    NOT NULL CHECK (channel IN ('EMAIL','POST','PHONE')),
  granted        INTEGER NOT NULL CHECK (granted IN (0,1)),
  recorded_on    TEXT    NOT NULL,
  recorded_by    INTEGER NOT NULL REFERENCES users(user_id)
);
CREATE INDEX IF NOT EXISTS ix_consents_customer ON consents(customer_id, channel, consent_id);

CREATE TABLE IF NOT EXISTS renewal_invitations (
  invitation_id  INTEGER PRIMARY KEY AUTOINCREMENT,
  policy_id      INTEGER NOT NULL REFERENCES policies(policy_id),
  sent_on        TEXT    NOT NULL,
  respond_by     TEXT    NOT NULL,
  response       TEXT    CHECK (response IS NULL OR response IN ('ACCEPTED','DECLINED','LAPSED')),
  responded_on   TEXT,
  UNIQUE (policy_id, sent_on)
);

CREATE TABLE IF NOT EXISTS checklist_items (
  item_id        INTEGER PRIMARY KEY AUTOINCREMENT,
  policy_id      INTEGER NOT NULL REFERENCES policies(policy_id),
  item_code      TEXT    NOT NULL CHECK (item_code IN ('SURVEY_REPORT','PHOTOS','ID_CHECK','FLOOD_CHECK','PRIOR_LOSSES')),
  done           INTEGER NOT NULL DEFAULT 0 CHECK (done IN (0,1)),
  done_by        INTEGER REFERENCES users(user_id),
  UNIQUE (policy_id, item_code)
);
