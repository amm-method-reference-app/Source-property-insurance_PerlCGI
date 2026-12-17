#!/usr/bin/perl
# Tests for the underwriting checklist: opening is idempotent, marking requires an open checklist,
# outstanding items are listed in standard order, the binding gate refuses an incomplete checklist
# and names what is missing, reopening an item blocks again, and access is enforced.
# Throwaway database built from the real schema. Run: perl t/checklist.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Checklist;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/check.db", '', '', { RaiseError => 1, PrintError => 0 });
END { $dbh->disconnect if $dbh }
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my %u;
for my $spec (['uw', 'UNDERWRITER'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, @$spec[0, 0, 1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Check','Cy')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'9 Tick Lane','Checkton','CK9 9TL','STEEL',2010,70000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
$dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
           deductible_cents, start_date, end_date) VALUES ('CHK-1',?,?,'QUOTED',70000000,150000,50000,'2026-08-01','2027-08-01')},
         undef, $cust, $prop);
my $pol = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');

# Before opening, the gate refuses and nothing is outstanding to mark.
eval { PIMS::Checklist::require_complete($dbh, $u{uw}, $pol) };
like($@, qr/has not been opened/, 'the gate refuses a policy whose checklist was never opened');
eval { PIMS::Checklist::mark($dbh, $u{uw}, $pol, 'PHOTOS', 1) };
like($@, qr/Open the checklist/, 'an item cannot be marked before the checklist is opened');

# Opening creates the five items, and is safe to repeat.
is(PIMS::Checklist::open_for($dbh, $u{uw}, $pol), 5, 'opening creates five items');
is(PIMS::Checklist::open_for($dbh, $u{uw}, $pol), 0, 'opening again creates nothing');
is_deeply(PIMS::Checklist::outstanding($dbh, $u{uw}, $pol),
          [qw(SURVEY_REPORT PHOTOS ID_CHECK FLOOD_CHECK PRIOR_LOSSES)],
          'all five items are outstanding in standard order');

# The gate blocks and names the missing items.
eval { PIMS::Checklist::require_complete($dbh, $u{uw}, $pol) };
like($@, qr/Checklist incomplete: SURVEY_REPORT, PHOTOS, ID_CHECK, FLOOD_CHECK, PRIOR_LOSSES/,
     'the gate lists every outstanding item');

# Mark four done; the gate still blocks and names the last one.
PIMS::Checklist::mark($dbh, $u{uw}, $pol, $_, 1) for qw(SURVEY_REPORT PHOTOS ID_CHECK FLOOD_CHECK);
is_deeply(PIMS::Checklist::outstanding($dbh, $u{uw}, $pol), ['PRIOR_LOSSES'], 'one item left outstanding');
eval { PIMS::Checklist::require_complete($dbh, $u{uw}, $pol) };
like($@, qr/Checklist incomplete: PRIOR_LOSSES$/, 'the gate names the one item still missing');

my $p = PIMS::Checklist::progress($dbh, $u{viewer}, $pol);
is($p->{done}, 4, 'progress counts four done');
is($p->{total}, 5, 'progress total is five');

# Completing the last item opens the gate.
PIMS::Checklist::mark($dbh, $u{uw}, $pol, 'PRIOR_LOSSES', 1);
ok(PIMS::Checklist::require_complete($dbh, $u{uw}, $pol), 'the gate passes once every item is done');
is_deeply(PIMS::Checklist::outstanding($dbh, $u{uw}, $pol), [], 'no items outstanding when complete');

# Reopening an item blocks the gate again, and records who did the work.
PIMS::Checklist::mark($dbh, $u{uw}, $pol, 'ID_CHECK', 0);
eval { PIMS::Checklist::require_complete($dbh, $u{uw}, $pol) };
like($@, qr/ID_CHECK/, 'reopening an item blocks binding again');
my ($by) = $dbh->selectrow_array(q{SELECT done_by FROM checklist_items WHERE policy_id = ? AND item_code = 'PHOTOS'}, undef, $pol);
is($by, $u{uw}{user_id}, 'the user who marked an item is recorded');
my ($reopened_by) = $dbh->selectrow_array(q{SELECT done_by FROM checklist_items WHERE policy_id = ? AND item_code = 'ID_CHECK'}, undef, $pol);
ok(!defined $reopened_by, 'a reopened item has no completing user');

# Validation.
eval { PIMS::Checklist::mark($dbh, $u{uw}, $pol, 'GARDEN', 1) };
like($@, qr/Checklist item must be one of/, 'an unknown checklist item is refused');
eval { PIMS::Checklist::mark($dbh, $u{uw}, $pol, 'PHOTOS', 'yes') };
like($@, qr/Done must be 1 or 0/, 'a non-binary done value is refused');
eval { PIMS::Checklist::open_for($dbh, $u{uw}, 99999) };
like($@, qr/Policy not found/, 'opening for an unknown policy refused');

# Access.
eval { PIMS::Checklist::mark($dbh, $u{viewer}, $pol, 'PHOTOS', 1) };
like($@, qr/Access denied/, 'viewer cannot mark checklist items');
is_deeply(PIMS::Checklist::outstanding($dbh, $u{viewer}, $pol), ['ID_CHECK'], 'viewer can read outstanding items');

is($dbh->selectrow_array(q{SELECT COUNT(*) FROM audit_log WHERE action IN ('checklist.done','checklist.reopen')}), 6,
   'each mark and reopen is audited');

# Binding: an open, incomplete checklist stops PIMS::Policy::bind; completing it lets the bind through.
require PIMS::Policy;
my $uw_bind = { user_id => $u{uw}{user_id}, role => 'UNDERWRITER' };
eval { PIMS::Policy::bind($dbh, $uw_bind, $pol) };
like($@, qr/Checklist incomplete: ID_CHECK/, 'bind is refused while the checklist has an open item');
is($dbh->selectrow_array(q{SELECT status FROM policies WHERE policy_id = ?}, undef, $pol), 'QUOTED',
   'a refused bind leaves the policy quoted');
PIMS::Checklist::mark($dbh, $u{uw}, $pol, 'ID_CHECK', 1);
PIMS::Policy::bind($dbh, $uw_bind, $pol);
is($dbh->selectrow_array(q{SELECT status FROM policies WHERE policy_id = ?}, undef, $pol), 'BOUND',
   'bind succeeds once every checklist item is done');

# A policy with no checklist still binds as before.
$dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
           deductible_cents, start_date, end_date) VALUES ('CHK-2',?,?,'QUOTED',70000000,150000,50000,'2026-08-01','2027-08-01')},
         undef, $cust, $prop);
my $plain = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
PIMS::Policy::bind($dbh, $uw_bind, $plain);
is($dbh->selectrow_array(q{SELECT status FROM policies WHERE policy_id = ?}, undef, $plain), 'BOUND',
   'a policy without a checklist binds without the gate');

done_testing();
