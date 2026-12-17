#!/usr/bin/perl
# Tests for the policy wording register: versions must rise with their effective dates, the
# wording in force on a date is the latest effective on or before it, policies get the wording
# from their start date, and earlier versions are never altered.
# Throwaway database built from the real schema. Run: perl t/wording.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Wording;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/wd.db", '', '', { RaiseError => 1, PrintError => 0 });
END { $dbh->disconnect if $dbh }
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my %u;
for my $spec (['admin', 'ADMIN'], ['underw', 'UNDERWRITER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, @$spec[0, 0, 1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

my $v1 = PIMS::Wording::add_version($dbh, $u{admin}, 'HOME_BUILDINGS', 1, '2020-01-01', 'Buildings wording 2020');
ok($v1, 'version 1 added');
PIMS::Wording::add_version($dbh, $u{admin}, 'HOME_BUILDINGS', 2, '2023-07-01', 'Buildings wording 2023');
PIMS::Wording::add_version($dbh, $u{admin}, 'HOME_CONTENTS', 1, '2021-04-01', 'Contents wording 2021');

# Rules on adding versions.
eval { PIMS::Wording::add_version($dbh, $u{admin}, 'HOME_BUILDINGS', 3, '2023-01-01', 'Too early') };
like($@, qr/Effective date must be after the latest version/, 'effective date before the latest refused');
eval { PIMS::Wording::add_version($dbh, $u{admin}, 'HOME_BUILDINGS', 2, '2025-01-01', 'Repeat version') };
like($@, qr/Version must be higher than the latest|UNIQUE/, 'repeated version number refused');
eval { PIMS::Wording::add_version($dbh, $u{admin}, 'HOME_BUILDINGS', 3, '2025-01-01', 'Buildings wording 2025') };
ok(!$@, 'a later version with a later date is accepted');
eval { PIMS::Wording::add_version($dbh, $u{admin}, 'BOATS', 1, '2025-01-01', 'Unknown') };
like($@, qr/Unknown product/, 'unknown product refused');
eval { PIMS::Wording::add_version($dbh, $u{admin}, 'HOME_CONTENTS', 2, '2024-13-01', 'Bad date') };
like($@, qr/not a real calendar date|must be a date/, 'impossible date refused');
eval { PIMS::Wording::add_version($dbh, $u{underw}, 'HOME_CONTENTS', 2, '2026-01-01', 'Denied') };
like($@, qr/Access denied/, 'underwriter cannot add wordings');

# Wording in force on dates.
is(PIMS::Wording::in_force($dbh, $u{underw}, 'HOME_BUILDINGS', '2019-12-31'), undef,
   'no wording before the first effective date');
is(PIMS::Wording::in_force($dbh, $u{underw}, 'HOME_BUILDINGS', '2020-01-01')->{version}, 1,
   'version 1 applies on its effective date');
is(PIMS::Wording::in_force($dbh, $u{underw}, 'HOME_BUILDINGS', '2023-06-30')->{version}, 1,
   'version 1 still applies the day before version 2');
is(PIMS::Wording::in_force($dbh, $u{underw}, 'HOME_BUILDINGS', '2023-07-01')->{version}, 2,
   'version 2 applies from its effective date');
is(PIMS::Wording::in_force($dbh, $u{underw}, 'HOME_BUILDINGS', '2030-01-01')->{version}, 3,
   'the latest version applies far in the future');
is(PIMS::Wording::in_force($dbh, $u{underw}, 'HOME_CONTENTS', '2025-01-01')->{title}, 'Contents wording 2021',
   'products are kept separate');

# Policy issue lookup: wording from the start date.
my $cust;
$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Wording','Will')});
$cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'3 Form Road','Docton','DO1 1AA','MASONRY',1995,50000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
$dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
           deductible_cents, start_date, end_date) VALUES ('WRD-OLD',?,?,'BOUND',40000000,90000,50000,'2022-09-01','2023-09-01')},
         undef, $cust, $prop);
my $old_pol = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
my $issued = PIMS::Wording::for_policy($dbh, $u{underw}, $old_pol, 'HOME_BUILDINGS');
is($issued->{version}, 1, 'policy started 2022-09-01 is issued on version 1');
eval { PIMS::Wording::for_policy($dbh, $u{underw}, 99999, 'HOME_BUILDINGS') };
like($@, qr/Policy not found/, 'unknown policy refused');

# History, oldest first, and earlier versions are untouched.
my $hist = PIMS::Wording::history($dbh, $u{underw}, 'HOME_BUILDINGS');
is(scalar @$hist, 3, 'three buildings versions in the history');
is($hist->[0]{version}, 1, 'history is oldest first');
is($hist->[0]{title}, 'Buildings wording 2020', 'version 1 title is unchanged after later versions');
eval { PIMS::Wording::history($dbh, $u{underw}, 'BOATS') };
like($@, qr/Unknown product/, 'history for an unknown product refused');

is($dbh->selectrow_array(q{SELECT COUNT(*) FROM audit_log WHERE action = 'wording.add'}), 4,
   'each added version is audited');

done_testing();
