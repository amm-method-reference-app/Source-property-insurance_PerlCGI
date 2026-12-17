#!/usr/bin/perl
# Business-rule and integration tests. Runs against a throwaway SQLite database in the temp folder,
# never against data/pims_demo.db. Run: perl t/business.t   (from the project folder)
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Config;
use PIMS::Money;
use PIMS::Security;
use PIMS::Customer;
use PIMS::Policy;
use PIMS::Claim;
use PIMS::Billing;
use PIMS::Report;
use PIMS::Jobs;

# ---- Money ----
is(PIMS::Money::parse_cents('1,234.5'), 123450, 'parses grouped decimal');
is(PIMS::Money::parse_cents('-0.05'), -5, 'parses negative cents');
eval { PIMS::Money::parse_cents('12.345') }; like($@, qr/not a valid/, 'rejects more than two decimals');
eval { PIMS::Money::parse_cents('abc') };    like($@, qr/not a valid/, 'rejects non-numeric');
is(PIMS::Money::format_cents(123456789), '1,234,567.89', 'formats with grouping');
is(PIMS::Money::percent_of(10000, 35), 35, 'basis-point percent rounds half-up');

# ---- Report CSV ----
is(PIMS::Report::csv_field('a,b'), '"a,b"', 'CSV quotes commas');
is(PIMS::Report::csv_field('say "hi"'), '"say ""hi"""', 'CSV doubles quotes');
is(PIMS::Report::csv_field('=SUM(A1)'), "'=SUM(A1)", 'CSV neutralises formula prefix');

# ---- Policy transitions (pure) ----
ok(PIMS::Policy::can_transition('QUOTED', 'BOUND'), 'QUOTED may bind');
ok(!PIMS::Policy::can_transition('EXPIRED', 'BOUND'), 'EXPIRED cannot be bound');
ok(!PIMS::Policy::can_transition('DECLINED', 'BOUND'), 'DECLINED cannot be bound');
ok(PIMS::Policy::can_transition('CANCELLED', 'BOUND'), 'cancelled policy may be reinstated');

# ---- Premium (pure) ----
my $p1 = PIMS::Policy::calculate_premium(sum_insured_cents => 40000000, construction => 'MASONRY', property_age => 10);
my $p2 = PIMS::Policy::calculate_premium(sum_insured_cents => 40000000, construction => 'FRAME', property_age => 10);
ok($p2 > $p1, 'frame construction rates above masonry');

# ---- Integration on a throwaway database ----
my $dir = tempdir(CLEANUP => 1);
my $db  = "$dir/test_demo.db";
my $dbh = DBI->connect("dbi:SQLite:dbname=$db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});
my $cfg = PIMS::Config->load;

sub mkuser {
    my ($name, $role) = @_;
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, $name, $name, $role, $salt, $hash);
    return $dbh->last_insert_id(undef, undef, 'users', 'user_id');
}
my $admin_id = mkuser('admin', 'ADMIN');
my $viewer_id = mkuser('viewer', 'VIEWER');
my $admin = { user_id => $admin_id, role => 'ADMIN' };
my $viewer = { user_id => $viewer_id, role => 'VIEWER' };

# Authentication and lockout
my $good = PIMS::Security::login($dbh, $cfg, 'admin', 'Pw-Test-2005!');
ok($good->{ok}, 'correct password logs in');
ok(PIMS::Security::current_user($dbh, $good->{session}), 'session resolves to a user');
my $bad = PIMS::Security::login($dbh, $cfg, 'admin', 'nope');
ok(!$bad->{ok}, 'wrong password is refused');
for (1 .. 5) { PIMS::Security::login($dbh, $cfg, 'viewer', 'wrong') }
my $locked = PIMS::Security::login($dbh, $cfg, 'viewer', 'Pw-Test-2005!');
ok(!$locked->{ok} && $locked->{reason} =~ /locked/, 'account locks after repeated failures, even with right password');

# Customer and property rules
my $cid = PIMS::Customer::create_customer($dbh, $admin, last_name => 'Rivera', first_name => 'Ana');
ok($cid, 'customer created');
eval { PIMS::Customer::create_customer($dbh, $admin, last_name => 'RIVERA', first_name => 'ana') };
like($@, qr/duplicate/i, 'case-insensitive duplicate customer blocked');
eval { PIMS::Customer::create_customer($dbh, $viewer, last_name => 'X', first_name => 'Y') };
like($@, qr/Access denied/, 'viewer cannot create customers');
my $pid = PIMS::Customer::add_property($dbh, $admin, customer_id => $cid, address => '1 Oak St', city => 'Leeds',
    postcode => 'LS1', construction => 'MASONRY', year_built => 1960, replacement_value => '450000');

# Quote, referral and bind
my $q = PIMS::Policy::quote($dbh, $admin, property_id => $pid, sum_insured => '400000', deductible => '250',
    start_date => '2026-01-01', end_date => '2027-01-01', cfg => $cfg);
is($q->{status}, 'QUOTED', 'normal premium is quoted');
PIMS::Policy::bind($dbh, $admin, $q->{policy_id});
eval { PIMS::Policy::bind($dbh, $admin, $q->{policy_id}) };
like($@, qr/Cannot/, 'rebinding a bound policy is refused');
eval { PIMS::Policy::quote($dbh, $admin, property_id => $pid, sum_insured => '999999999',
    start_date => '2026-01-01', end_date => '2027-01-01', cfg => $cfg) };
like($@, qr/cannot exceed/, 'sum insured above replacement value refused');

my $small = PIMS::Config->load;
{
    local $ENV{PIMS_REFERRAL_PREMIUM_CENTS} = 1;   # force referral
    my $cfg2 = PIMS::Config->load;
    my $ref = PIMS::Policy::quote($dbh, $admin, property_id => $pid, sum_insured => '300000',
        start_date => '2026-01-01', end_date => '2027-01-01', cfg => $cfg2);
    is($ref->{status}, 'REFERRED', 'premium above threshold is referred');
    my $viewer_bind = eval { PIMS::Policy::bind($dbh, $viewer, $ref->{policy_id}) };
    like($@, qr/Access denied/, 'viewer cannot bind a referred policy');
}

# Claims
my $clm_id = mkuser('claims', 'CLAIMS');
my $clm = { user_id => $clm_id, role => 'CLAIMS' };
my $c = PIMS::Claim::open_claim($dbh, $clm, policy_id => $q->{policy_id}, loss_date => '2026-03-01',
    description => 'Storm damage');
eval { PIMS::Claim::pay($dbh, $clm, $c->{claim_id}, '100', $cfg) };
like($@, qr/exceeds the outstanding reserve/, 'payment without reserve refused');
PIMS::Claim::set_reserve($dbh, $clm, $c->{claim_id}, '5000');
PIMS::Claim::pay($dbh, $clm, $c->{claim_id}, '1200', $cfg);
eval { PIMS::Claim::pay($dbh, $clm, $c->{claim_id}, '4000', $cfg) };
like($@, qr/exceeds the outstanding reserve/, 'payment over reserve refused');
eval { PIMS::Claim::pay($dbh, $clm, $c->{claim_id}, '12000', $cfg) };
like($@, qr/ADMIN approver/, 'payment over approval threshold needs ADMIN');
PIMS::Claim::pay($dbh, $admin, $c->{claim_id}, '1000', $cfg);
is($dbh->selectrow_array('SELECT paid_cents FROM claims WHERE claim_id=?', undef, $c->{claim_id}), 220000,
   'paid total is the sum of payments');

# Billing
my $inv = PIMS::Billing::raise_invoice($dbh, $admin, $q->{policy_id}, '400.00', '2026-06-01');
PIMS::Billing::record_payment($dbh, $admin, $inv, '150.25');
is(PIMS::Billing::balance($dbh, $inv), 24975, 'balance after partial payment');
eval { PIMS::Billing::record_payment($dbh, $admin, $inv, '999') };
like($@, qr/exceeds the open balance/, 'overpayment refused');
PIMS::Billing::record_payment($dbh, $admin, $inv, '249.75');
is($dbh->selectrow_array('SELECT status FROM invoices WHERE invoice_id=?', undef, $inv), 'PAID', 'invoice paid in full');

# Transactional rollback: a failing transaction leaves no partial rows
my $before = $dbh->selectrow_array('SELECT COUNT(*) FROM audit_log');
eval {
    PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO audit_log (action, entity, outcome) VALUES ('test.partial','x','OK')});
        die "injected failure\n";
    });
};
like($@, qr/injected failure/, 'injected failure propagates');
is($dbh->selectrow_array('SELECT COUNT(*) FROM audit_log'), $before, 'failed transaction rolled back');

# Batch jobs are idempotent
my $first = PIMS::Jobs::expire_policies($dbh, '2028-01-01');
ok($first->{expired} > 0, 'expiry job expires bound policies past end date');
my $second = PIMS::Jobs::expire_policies($dbh, '2028-01-01');
is($second->{expired}, 0, 'rerunning the expiry job changes nothing');

$dbh->disconnect;
done_testing();
