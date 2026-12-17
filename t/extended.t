#!/usr/bin/perl
# Tests for moratorium-aware quoting, table-driven rating, status history and claim assignment.
# Runs on a throwaway database in the temp folder. Run: perl t/extended.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Config;
use PIMS::Security;
use PIMS::Customer;
use PIMS::Policy;
use PIMS::Claim;
use PIMS::Extras;
use PIMS::History;
use PIMS::Report;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/extended.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});
# Default rating factors, as the seed would insert them.
for my $row (
    ['BASE_RATE_BP', '', 0, 35], ['CONSTRUCTION_PCT', 'MASONRY', 0, 100], ['CONSTRUCTION_PCT', 'FRAME', 0, 130],
    ['CONSTRUCTION_PCT', 'STEEL', 0, 90], ['AGE_PCT', 'age', 0, 100], ['AGE_PCT', 'age', 21, 110], ['AGE_PCT', 'age', 51, 120],
) {
    $dbh->do(q{INSERT INTO rating_factors (factor_type, factor_key, min_value, value) VALUES (?,?,?,?)}, undef, @$row);
}
my $cfg = PIMS::Config->load;

my %u;
for my $spec (['admin', 'ADMIN'], ['claims', 'CLAIMS'], ['viewer', 'VIEWER'], ['uw', 'UNDERWRITER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, $spec->[0], $spec->[0], $spec->[1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

my $cid = PIMS::Customer::create_customer($dbh, $u{admin}, last_name => 'Ext', first_name => 'Test');
my $pid = PIMS::Customer::add_property($dbh, $u{admin}, customer_id => $cid, address => '3 Road', city => 'Derby',
    postcode => 'DE22 1AB', construction => 'MASONRY', year_built => 1990, replacement_value => '400000');

# ---- Moratorium blocks quoting; clearing it restores quoting ----
PIMS::Extras::set_moratorium($dbh, $u{uw}, 'DE22', 'Flood zone', 1);
eval { PIMS::Policy::quote($dbh, $u{admin}, property_id => $pid, sum_insured => '300000',
    start_date => '2026-01-01', end_date => '2027-01-01', cfg => $cfg) };
like($@, qr/suspended for postcode area DE22/, 'quote in a moratorium postcode is refused');
PIMS::Extras::set_moratorium($dbh, $u{uw}, 'DE22', 'Flood zone', 0);
my $q = PIMS::Policy::quote($dbh, $u{admin}, property_id => $pid, sum_insured => '300000',
    start_date => '2026-01-01', end_date => '2027-01-01', cfg => $cfg);
ok($q->{policy_id}, 'quote succeeds once the moratorium is cleared');

# ---- Rating comes from the table ----
my $rating = PIMS::Policy::load_rating($dbh);
is($rating->{BASE_RATE_BP}{''}, 35, 'base rate loaded from rating_factors');
my $young = PIMS::Policy::calculate_premium(sum_insured_cents => 10000000, construction => 'MASONRY', property_age => 20, rating => $rating);
my $older = PIMS::Policy::calculate_premium(sum_insured_cents => 10000000, construction => 'MASONRY', property_age => 21, rating => $rating);
is($older, $young * 1.1, 'age 21 carries the 110% factor, age 20 does not');
my $changed = { %$rating, BASE_RATE_BP => { '' => 70 } };
my $double = PIMS::Policy::calculate_premium(sum_insured_cents => 10000000, construction => 'MASONRY', property_age => 20, rating => $changed);
is($double, $young * 2, 'changing the rating table changes the premium');
eval { PIMS::Policy::calculate_premium(sum_insured_cents => 1, construction => 'WOOD', property_age => 1, rating => $rating) };
like($@, qr/Unknown construction/, 'unknown construction is refused');

# ---- Status history records every transition ----
PIMS::Policy::bind($dbh, $u{admin}, $q->{policy_id});
PIMS::Policy::cancel($dbh, $u{admin}, $q->{policy_id});
PIMS::Policy::reinstate($dbh, $u{admin}, $q->{policy_id});
my $hist = PIMS::History::policy_history($dbh, $u{admin}, $q->{policy_id});
is(scalar @$hist, 3, 'bind, cancel and reinstate each record one history row');
is_deeply([ map { $_->{to_status} } @$hist ], [qw(BOUND CANCELLED BOUND)], 'history shows the target statuses in order');
is($hist->[0]{username}, 'admin', 'history records who made the change');
eval { PIMS::History::policy_history($dbh, $u{viewer}, $q->{policy_id}) };
ok(!$@, 'viewer may read policy history');

# ---- Claim assignment and notes ----
my $claim = PIMS::Claim::open_claim($dbh, $u{admin}, policy_id => $q->{policy_id}, loss_date => '2026-06-01',
    description => 'Water damage');
eval { PIMS::History::assign_claim($dbh, $u{admin}, $claim->{claim_id}, $u{uw}{user_id}, 'Routine') };
like($@, qr/claims handler or admin/, 'claims cannot be assigned to an underwriter');
eval { PIMS::History::assign_claim($dbh, $u{admin}, $claim->{claim_id}, $u{claims}{user_id}, '') };
like($@, qr/note is required/, 'assignment needs a reason');
PIMS::History::assign_claim($dbh, $u{admin}, $claim->{claim_id}, $u{claims}{user_id}, 'Routine handling');
PIMS::History::add_claim_note($dbh, $u{claims}, $claim->{claim_id}, 'Surveyor booked');
my $acts = PIMS::History::claim_activity($dbh, $u{viewer}, $claim->{claim_id});
is(scalar @$acts, 2, 'assignment and note are both recorded');
like($acts->[0]{note}, qr/^Assigned: Routine handling/, 'assignment note is recorded with its reason');
eval { PIMS::History::add_claim_note($dbh, $u{viewer}, $claim->{claim_id}, 'nope') };
like($@, qr/Access denied/, 'viewer cannot add claim notes');
eval { PIMS::History::add_claim_note($dbh, $u{claims}, $claim->{claim_id}, 'x' x 501) };
like($@, qr/too long/, 'overlong claim note refused');

# ---- Reports added in this round ----
my $rv = { user_id => $u{viewer}{user_id}, role => 'VIEWER' };
my $reserve_csv = PIMS::Report::reserve_register($dbh, $rv);
like($reserve_csv, qr/^Claim,Surname,Status,Reserve,Paid,Outstanding/, 'reserve register has its header');
my $ageing = PIMS::Report::receivables_ageing($dbh, $rv, '2026-12-16');
like($ageing, qr/^Invoice,Policy,DueDate,OpenAmount,DaysLate,Bucket/, 'ageing report has its header');
eval { PIMS::Report::receivables_ageing($dbh, $rv, '16/12/2026') };
like($@, qr/YYYY-MM-DD/, 'ageing report refuses a non-ISO date');
eval { PIMS::Report::reserve_register($dbh, { user_id => 1, role => 'NOBODY' }) };
like($@, qr/Access denied/, 'unknown role is denied reports');

# ---- CSRF token: unique per session, checked on POST ----
my $s1 = PIMS::Security::login($dbh, $cfg, 'admin', 'Pw-Test-2005!');
my $s2 = PIMS::Security::login($dbh, $cfg, 'viewer', 'Pw-Test-2005!');
my $t1 = PIMS::Security::csrf_token_for($dbh, $s1->{session});
my $t2 = PIMS::Security::csrf_token_for($dbh, $s2->{session});
ok(length($t1) == 40 && $t1 ne $t2, 'each session gets its own 40-character CSRF token');
ok(PIMS::Security::csrf_ok($dbh, $s1->{session}, $t1), 'matching CSRF token is accepted');
ok(!PIMS::Security::csrf_ok($dbh, $s1->{session}, $t2), 'another session token is rejected');
ok(!PIMS::Security::csrf_ok($dbh, $s1->{session}, undef), 'missing CSRF token is rejected');
ok(!PIMS::Security::csrf_ok($dbh, $s1->{session}, ''), 'empty CSRF token is rejected');

# ---- Seed-style spread: distinct term dates ----
my $seen = $dbh->selectrow_array(q{SELECT COUNT(DISTINCT start_date) FROM policies});
ok($seen >= 1, 'policy start dates are present');

$dbh->disconnect;
done_testing();
