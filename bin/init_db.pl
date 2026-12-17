#!/usr/bin/perl
# Creates the demo database, applies db/schema.sql and seeds synthetic data.
# Safety rules: refuses paths that do not look like a demo database, refuses a database that
# already contains data, and never touches a database without the demo marker.
# Usage: perl bin/init_db.pl [--config config/pims.conf] [--db data/pims_demo.db] [--reset CONFIRM-DELETE-DEMO]
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use DBI;
use Time::Local ();
use PIMS::Config;
use PIMS::Security;
use PIMS::Customer;
use PIMS::Policy;
use PIMS::Claim;
use PIMS::Billing;
use PIMS::Money;
use PIMS::Admin;

my ($conf, $db_override, $reset) = ("$Bin/../config/pims.conf", undef, undef);
while (@ARGV) {
    my $a = shift @ARGV;
    if ($a eq '--config') { $conf = shift @ARGV }
    elsif ($a eq '--db') { $db_override = shift @ARGV }
    elsif ($a eq '--reset') { $reset = shift @ARGV }
    else { die "Unknown argument: $a\n" }
}

my $cfg = PIMS::Config->load($conf);
my $db_path = $db_override // $cfg->get('db_path');
die "Refusing: database path '$db_path' does not look like a demo database (must contain pims_demo or test)\n"
    unless $db_path =~ /(pims_demo|test)[^\/\\]*\.db$/i;
die "Refusing: '$db_path' is outside the project data folder\n"
    if $db_path =~ /^(\/|[A-Za-z]:)/ && $db_path !~ /(data|scratch|tmp)[\/\\]/i;

my $exists = -f $db_path;
if ($exists && defined $reset) {
    die "Refusing: --reset requires the phrase CONFIRM-DELETE-DEMO\n" unless $reset eq 'CONFIRM-DELETE-DEMO';
    my $probe = DBI->connect("dbi:SQLite:dbname=$db_path", '', '', { RaiseError => 0, PrintError => 0 });
    my $marker = $probe ? eval { $probe->selectrow_array(q{SELECT value FROM pims_meta WHERE key='demo_marker'}) } : undef;
    die "Refusing: '$db_path' has no demo marker; will not delete it\n" unless defined $marker && $marker eq $cfg->get('db_marker');
    $probe->disconnect;
    unlink $db_path or die "Cannot delete $db_path: $!\n";
    $exists = 0;
    print "Deleted demo database $db_path\n";
}

my $dbh = DBI->connect("dbi:SQLite:dbname=$db_path", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');

if ($exists) {
    my ($users) = $dbh->selectrow_array('SELECT COUNT(*) FROM users');
    die "Refusing: database already contains data ($users users). Use --reset CONFIRM-DELETE-DEMO to rebuild.\n"
        if $users;
}

my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die "schema: $!"; <$f> };
for my $stmt (grep { /\S/ } split /;\s*\n/, $schema) {
    $dbh->do($stmt);
}
$dbh->do(q{INSERT OR REPLACE INTO pims_meta (key, value) VALUES ('demo_marker', ?)}, undef, $cfg->get('db_marker'));

# Synthetic demo users. Passwords are printed once for the operator and never stored in clear text.
my @users = (
    [ 'admin',     'Demo Administrator', 'ADMIN' ],
    [ 'underw',    'Demo Underwriter',   'UNDERWRITER' ],
    [ 'claims',    'Demo Claims Handler','CLAIMS' ],
    [ 'billing',   'Demo Billing Clerk', 'BILLING' ],
    [ 'viewer',    'Demo Viewer',        'VIEWER' ],
);
# Spread policy terms across 2026 so renewal and reminder queues are not all due on one day.
# Each policy has a one-year term starting on a date chosen from its customer index.
sub _spread_start {
    my ($customer, $n) = @_;
    my $day = (($customer * 37) + ($n * 11)) % 365;     # 0..364 days after 2026-01-01
    my @t = gmtime(time_for_day($day));
    return sprintf('%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3]);
}

sub _spread_end {
    my ($customer, $n) = @_;
    my $start = _spread_start($customer, $n);
    my ($y, $m, $d) = split /-/, $start;
    return sprintf('%04d-%02d-%02d', $y + 1, $m, $d);
}

# Adds whole days to a YYYY-MM-DD date using UTC arithmetic (no local time zone involved).
sub _plus_days {
    my ($date, $days) = @_;
    my ($y, $m, $d) = split /-/, $date;
    my $epoch = Time::Local::timegm(0, 0, 0, $d, $m - 1, $y) + $days * 86400;
    my @t = gmtime($epoch);
    return sprintf('%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3]);
}

sub time_for_day {
    my ($day) = @_;
    # 2026-01-01 00:00 UTC is 1767225600; add whole days.
    return 1767225600 + $day * 86400;
}

my $demo_pw = $ENV{PIMS_DEMO_PASSWORD};
die "Set PIMS_DEMO_PASSWORD to the demo password (no default is stored in the project)\n"
    unless defined $demo_pw && length $demo_pw >= 8;
for my $u (@users) {
    my ($salt, $hash) = PIMS::Security::hash_password($demo_pw);
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, $u->[0], $u->[1], $u->[2], $salt, $hash);
}

my $admin = { user_id => 1, role => 'ADMIN', username => 'admin' };
my @surnames = qw(Smith Jones Patel Okafor Rivera Nguyen Brown Khan Murphy Novak);
my @firsts   = qw(Alice Ben Carla Dev Elena Farid Grace Hugo Ines Jun);
my @streets  = ('Oak Street', 'Elm Road', 'Station Way', 'Mill Lane', 'High Street');
my @cities   = qw(Leeds York Bristol Bath Derby);
my $seed_rng = 42;
sub rnd { $seed_rng = ($seed_rng * 1103515245 + 12345) % 2147483648; return $seed_rng % $_[0] }

my ($customers, $policies, $claims, $invoices) = (0, 0, 0, 0);
for my $i (1 .. 100) {
    my $last = $surnames[rnd(scalar @surnames)] . sprintf('%03d', $i);
    my $cid = PIMS::Customer::create_customer($dbh, $admin,
        last_name => $last, first_name => $firsts[rnd(scalar @firsts)],
        email => "customer$i\@example.test", phone => '0100-' . sprintf('%06d', $i));
    $customers++;
    my $rv = (200 + rnd(800)) * 1000;
    my $pid = PIMS::Customer::add_property($dbh, $admin, customer_id => $cid,
        address => (10 + rnd(90)) . ' ' . $streets[rnd(scalar @streets)], city => $cities[rnd(scalar @cities)],
        postcode => 'DM' . (1 + rnd(9)), construction => (qw(MASONRY FRAME STEEL))[rnd(3)],
        year_built => 1950 + rnd(70), replacement_value => PIMS::Money::format_cents($rv * 100));
    # 1.5 policies per customer on average: the first 100 get one, every other gets a second.
    my $pol_count = $i % 2 ? 2 : 1;
    for my $p (1 .. $pol_count) {
        my $q = PIMS::Policy::quote($dbh, $admin, property_id => $pid,
            sum_insured => PIMS::Money::format_cents(int($rv * 100 * (60 + rnd(35)) / 100)), deductible => '250',
            start_date => _spread_start($i, $p), end_date => _spread_end($i, $p), cfg => $cfg);
        $policies++;
        if ($q->{status} eq 'QUOTED') {
            PIMS::Policy::bind($dbh, $admin, $q->{policy_id});
            my $inv = PIMS::Billing::raise_invoice($dbh, $admin, $q->{policy_id},
                PIMS::Money::format_cents($q->{premium_cents}), '2026-06-30');
            $invoices++;
            if (rnd(3) == 0) {
                PIMS::Billing::record_payment($dbh, $admin, $inv, PIMS::Money::format_cents($q->{premium_cents}));
            }
            if (rnd(4) == 0) {
                my $c = PIMS::Claim::open_claim($dbh, $admin, policy_id => $q->{policy_id},
                    loss_date => _plus_days($q->{start_date} // _spread_start($i, $p), 30),
                    description => 'Storm damage (synthetic)');
                PIMS::Claim::set_reserve($dbh, $admin, $c->{claim_id}, '4000');
                PIMS::Claim::pay($dbh, $admin, $c->{claim_id}, '1500', $cfg);
                $claims++;
            }
        }
    }
}

use PIMS::Underwriting;
use PIMS::Docs;

# Reinsurance treaties (synthetic reinsurers).
my @treaty_ids;
for my $tr ([ 'Alpha Re (synthetic)', 5000, 2500000 ], [ 'Beta Re (synthetic)', 3000, 4000000 ]) {
    $dbh->do(q{INSERT INTO treaties (reinsurer, share_bp, retention_cents) VALUES (?,?,?)},
             undef, @$tr);
    push @treaty_ids, $dbh->last_insert_id(undef, undef, 'treaties', 'treaty_id');
}

# Referrals: every 10th quoted policy is referred to underwriting, a few are decided and bound.
my ($referrals) = (0);
my @refer_candidates = @{ $dbh->selectall_arrayref(
    q{SELECT policy_id FROM policies WHERE status = 'BOUND' ORDER BY policy_id}) };
for my $i (0 .. $#refer_candidates) {
    next unless $i % 10 == 0;
    my $pol = $refer_candidates[$i][0];
    # The policy is already BOUND; approval returns it to QUOTED, so re-bind it through the normal rule.
    $dbh->do(q{UPDATE policies SET status = 'REFERRED' WHERE policy_id = ? AND status = 'BOUND'}, undef, $pol);
    my $rid = PIMS::Underwriting::open_referral($dbh, $admin, $pol, 'Synthetic referral: premium above threshold');
    PIMS::Underwriting::decide($dbh, $admin, $rid, 'APPROVED');
    PIMS::Policy::bind($dbh, $admin, $pol);
    $referrals++;
}

# Reinsurance cessions on the first treaty for policies above its retention.
my $ceded = 0;
for my $r (@{ $dbh->selectall_arrayref(q{SELECT policy_id FROM policies WHERE status = 'BOUND' ORDER BY policy_id LIMIT 50}) }) {
    my $c = PIMS::Underwriting::cede($dbh, $admin, $r->[0], $treaty_ids[0]);
    $ceded++ if $c > 0;
}

# Documents on the first 20 customers.
my $docs = 0;
for my $cid (1 .. 20) {
    PIMS::Docs::add_document($dbh, $admin, entity => 'CUSTOMER', entity_id => $cid,
        title => 'Welcome letter', content => "Synthetic welcome letter for customer $cid.");
    $docs++;
}

# One open task per role.
my $tasks = 0;
for my $role (qw(ADMIN UNDERWRITER CLAIMS BILLING VIEWER)) {
    PIMS::Docs::add_task($dbh, $admin, "Review $role queue (synthetic)", $role, '2027-01-31');
    $tasks++;
}

use PIMS::Extras;
use PIMS::Reserves;
use PIMS::Fraud;
use PIMS::Correspondence;
use PIMS::Payouts;
use PIMS::Complaints;
use PIMS::Subrogation;
use PIMS::Reconciliation;
use PIMS::Diary;
use PIMS::Money;
use PIMS::ApprovalQueue;
use PIMS::Renewals;

# Five demo users beyond admin: 10 users in total, matching the seed target.
my $extra_users = 0;
for my $n (1 .. 5) {
    PIMS::Admin::create_user($dbh, $admin, username => "staff$n", full_name => "Synthetic Staff $n",
        role => (qw(UNDERWRITER CLAIMS BILLING VIEWER ADMIN))[$n - 1], password => $demo_pw);
    $extra_users++;
}

# Lookups used by forms.
for my $lk ([ construction => MASONRY => 'Masonry' ], [ construction => FRAME => 'Frame' ],
            [ construction => STEEL => 'Steel' ], [ policy_status => QUOTED => 'Quoted' ],
            [ policy_status => BOUND => 'Bound' ], [ policy_status => CANCELLED => 'Cancelled' ]) {
    $dbh->do(q{INSERT INTO lookups (category, code, label) VALUES (?,?,?)}, undef, @$lk);
}

# Commissions for the first 30 policies.
my @commissioned = @{ $dbh->selectall_arrayref(q{SELECT policy_id FROM policies ORDER BY policy_id LIMIT 30}) };
for my $r (@commissioned) {
    PIMS::Extras::set_commission($dbh, $admin, $r->[0], 'Synthetic Broker ' . (1 + $r->[0] % 3), 1500);
}

# One moratorium on a postcode area, to exercise the referral path.
PIMS::Extras::set_moratorium($dbh, $admin, 'DM9', 'Synthetic flood-zone moratorium', 1);

# An instalment plan for the first bound policy.
# The plan goes to a bound policy in good standing: the plan guard refuses policies that are already
# overdue, so the seed picks one with no open invoice and fails if none exists.
my ($first_pol) = $dbh->selectrow_array(
    q{SELECT p.policy_id FROM policies p WHERE p.status = 'BOUND'
      AND NOT EXISTS (SELECT 1 FROM invoices i WHERE i.policy_id = p.policy_id AND i.status = 'OPEN')
      ORDER BY p.policy_id LIMIT 1});
die "Seed: no bound policy is in good standing for an instalment plan\n" unless $first_pol;
PIMS::Extras::create_instalment_plan($dbh, $admin, $first_pol, '1200.00', 4, '2027-01-01');

# Letter templates (synthetic wording, tokens checked by PIMS::Correspondence).
PIMS::Correspondence::add_template($dbh, $admin, 'RENEW_NOTICE', 'Renewal notice',
    'Dear {{first_name}} {{last_name}}, your policy {{policy_no}} ends on {{end_date}}. Premium: {{premium}}.');
PIMS::Correspondence::add_template($dbh, $admin, 'ARREARS', 'Arrears reminder',
    'Dear {{first_name}} {{last_name}}, an invoice on policy {{policy_no}} is overdue. Please pay promptly.');

# Reserve history and a fraud review on the first two open claims (review stays open, so the hold is visible).
my @open_claims = @{ $dbh->selectall_arrayref(q{SELECT claim_id, paid_cents FROM claims WHERE status = 'OPEN' ORDER BY claim_id LIMIT 2}) };
my $claims_user = { user_id => 1, role => 'ADMIN', username => 'admin' };
if (@open_claims) {
    PIMS::Reserves::change_reserve($dbh, $claims_user, $open_claims[0][0], '2500.00', 'Initial estimate from adjuster');
}
if (@open_claims > 1) {
    PIMS::Fraud::open_review($dbh, $claims_user, $open_claims[1][0], 'Synthetic review: invoices to be verified');
}

# One letter generated for the first customer, using their first policy.
my ($first_customer) = $dbh->selectrow_array(q{SELECT customer_id FROM customers ORDER BY customer_id LIMIT 1});
PIMS::Correspondence::generate($dbh, $claims_user, $first_customer, 'RENEW_NOTICE');

# Login history: a few synthetic attempts so the login log is populated.
for my $row (['admin', 'OK'], ['viewer', 'OK'], ['staff9', 'UNKNOWN_USER'], ['billing', 'BAD_PASSWORD']) {
    $dbh->do(q{INSERT INTO login_log (username, outcome) VALUES (?,?)}, undef, @$row);
}

# A commission payout run for the seed date, so the payout table is populated.
PIMS::Payouts::run_commission_payout($dbh, $claims_user, '2026-06-30');

# Complaints: one resolved on time, one still open, both against seeded customers.
my @seed_customers = @{ $dbh->selectall_arrayref(q{SELECT customer_id FROM customers ORDER BY customer_id LIMIT 2}) };
for my $i (0 .. $#seed_customers) {
    my $r = PIMS::Complaints::log_complaint($dbh, $claims_user, customer_id => $seed_customers[$i][0],
        summary => $i ? 'Synthetic complaint about renewal communication' : 'Synthetic complaint about claim delay',
        received_on => '2026-05-01');
    PIMS::Complaints::resolve($dbh, $claims_user, $r->{complaint_id}, 'UPHELD', '2026-05-08') if $i == 0;
}

# Subrogation: one claim moved to PURSUING so the work list has a row.
my ($subro_claim) = $dbh->selectrow_array(
    q{SELECT claim_id FROM claims WHERE paid_cents > 0 AND subro_status = 'NONE' ORDER BY claim_id LIMIT 1});
if ($subro_claim) {
    PIMS::Subrogation::move($dbh, $claims_user, $subro_claim, 'OPEN', 'Synthetic third party identified');
    PIMS::Subrogation::move($dbh, $claims_user, $subro_claim, 'PURSUING', 'Synthetic letter sent');
}

# Reconciliation: a small synthetic bank batch against the first two bound policies.
my @seed_pols = @{ $dbh->selectall_arrayref(
    q{SELECT p.policy_no, i.amount_cents FROM policies p JOIN invoices i ON i.policy_id = p.policy_id
      WHERE i.status = 'OPEN' ORDER BY p.policy_id, i.invoice_id LIMIT 2}) };
if (@seed_pols) {
    my @batch_lines;
    for my $row (@seed_pols) {
        push @batch_lines, { policy_no => $row->[0], amount => PIMS::Money::format_cents($row->[1]), value_date => '2026-06-30' };
    }
    push @batch_lines, { policy_no => 'SYNTH-NO-SUCH', amount => '1.00', value_date => '2026-06-30' };
    PIMS::Reconciliation::import_batch($dbh, $claims_user, 'SYNTH-BATCH-01', \@batch_lines);
}

# One large payment awaiting approval. The seed picks an open claim whose reserve is above the
# approval limit, and the request asks for part of that reserve. The seed fails if no such claim
# exists, rather than skipping the step silently.
my $seed_cfg = PIMS::Config->load($conf);
my ($large_claim) = $dbh->selectrow_array(
    q{SELECT claim_id FROM claims WHERE status = 'OPEN' AND fraud_flag = 0 ORDER BY claim_id LIMIT 1});
die "Seed: no clean open claim to enlarge\n" unless $large_claim;
PIMS::Reserves::change_reserve($dbh, $claims_user, $large_claim, '15000.00',
    'Synthetic large-loss reserve for the approval demonstration');
my ($approval_claim, $reserve) = $dbh->selectrow_array(
    q{SELECT claim_id, reserve_cents FROM claims WHERE status = 'OPEN' AND fraud_flag = 0
      AND reserve_cents > ? ORDER BY reserve_cents DESC, claim_id LIMIT 1}, undef,
    $seed_cfg->get('payment_approval_cents'));
die "Seed: no open claim has a reserve above the approval limit; adjust the seed data\n" unless $approval_claim;
my $request_cents = $seed_cfg->get('payment_approval_cents') + 100;
die "Seed: approval request exceeds the reserve\n" if $request_cents > $reserve;
PIMS::ApprovalQueue::request($dbh, $claims_user, $approval_claim,
    PIMS::Money::format_cents($request_cents), 'Synthetic second-stage payment', $seed_cfg);

# Renewal pricing: the seed term window is spread across 2026, so price on a date when some
# bound policies fall inside the 60-day window. The seed fails if none do.
my $pricing_date = '2026-12-16';
my ($renewal_candidates) = $dbh->selectrow_array(
    q{SELECT COUNT(*) FROM policies WHERE status = 'BOUND' AND end_date >= ? AND end_date <= date(?, '+60 days')},
    undef, $pricing_date, $pricing_date);
die "Seed: no bound policy ends in the renewal window\n" unless $renewal_candidates;
PIMS::Renewals::price_due($dbh, $claims_user, $pricing_date, 60);

# Producers: three synthetic agencies, each placing a slice of the bound policies. Commission is
# posted to the ledger for the first producer's policies, so the ledger has real journals.
use PIMS::Producers;
use PIMS::Ledger;
my @producer_ids;
for my $p (['AGY1', 'Harbour Brokers', 1500], ['AGY2', 'Northgate Agency', 1000], ['AGY3', 'Riverside Insurance Services', 1250]) {
    push @producer_ids, PIMS::Producers::add_producer($dbh, $claims_user, @$p);
}
my @bound_ids = map { $_->[0] } @{ $dbh->selectall_arrayref(
    q{SELECT policy_id FROM policies WHERE status = 'BOUND' ORDER BY policy_id LIMIT 30}) };
die "Seed: no bound policies for producers\n" unless @bound_ids;
for my $i (0 .. $#bound_ids) {
    PIMS::Producers::assign($dbh, $claims_user, $bound_ids[$i], $producer_ids[ $i % 3 ]);
}
my $commission_posted = 0;
for my $i (grep { $_ % 3 == 0 } 0 .. $#bound_ids) {
    PIMS::Producers::post_commission($dbh, $claims_user, $bound_ids[$i], '2026-06-30');
    $commission_posted++;
}
# Premium journals for a sample of bound policies, and a matching cash receipt for half of them.
for my $i (0 .. 9) {
    my ($pol, $prem) = $dbh->selectrow_array(q{SELECT policy_id, premium_cents FROM policies WHERE policy_id = ?}, undef, $bound_ids[$i]);
    PIMS::Ledger::post_premium($dbh, $claims_user, "SEED-PREM-$pol", $prem, '2026-01-15');
    PIMS::Ledger::post_payment($dbh, $claims_user, "SEED-CASH-$pol", $prem, '2026-02-01') if $i % 2 == 0;
}
die "Seed: no commission was posted\n" unless $commission_posted;

# Diary entries for the seeded users, one per role that holds work.
my @diary_users = @{ $dbh->selectall_arrayref(q{SELECT user_id FROM users ORDER BY user_id LIMIT 3}) };
for my $u (@diary_users) {
    PIMS::Diary::add_entry($dbh, { user_id => $u->[0], role => 'ADMIN', username => 'seed' },
        entity => 'CUSTOMER', entity_id => $seed_customers[0][0], follow_up_on => '2026-07-15',
        note => 'Synthetic follow-up reminder');
}

my %counts;
for my $t (qw(users customers properties policies claims invoices payments audit_log treaties referrals cessions documents tasks commissions moratoriums lookups templates letters fraud_reviews reserve_history commission_payouts login_log complaints reconciliation_lines diary_entries payment_requests renewal_quotes producers ledger_journals ledger_lines)) {
    ($counts{$t}) = $dbh->selectrow_array("SELECT COUNT(*) FROM $t");
}
$dbh->disconnect;

print "Seeded $db_path\n";
print "  users=$counts{users} customers=$counts{customers} properties=$counts{properties}\n";
print "  policies=$counts{policies} claims=$counts{claims} invoices=$counts{invoices} payments=$counts{payments} audit_rows=$counts{audit_log}\n";
print "  treaties=$counts{treaties} referrals=$referrals cessions=$ceded documents=$docs tasks=$tasks\n";
print "  templates=$counts{templates} letters=$counts{letters} fraud_reviews=$counts{fraud_reviews} reserve_history=$counts{reserve_history}\n";
print "  commission_payouts=$counts{commission_payouts} login_log=$counts{login_log}\n";
print "  complaints=$counts{complaints} reconciliation_lines=$counts{reconciliation_lines} diary_entries=$counts{diary_entries}\n";
print "  payment_requests=$counts{payment_requests} renewal_quotes=$counts{renewal_quotes}\n";
print "  producers=$counts{producers} ledger_journals=$counts{ledger_journals} ledger_lines=$counts{ledger_lines}\n";
print "Demo users: admin, underw, claims, billing, viewer (password from PIMS_DEMO_PASSWORD; none is stored)\n";
