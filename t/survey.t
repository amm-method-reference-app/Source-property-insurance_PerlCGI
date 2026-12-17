#!/usr/bin/perl
# Tests for property surveys: working-day rule, past and far-future refusal, one booked survey per
# property, completing and cancelling only booked surveys, the day sheet, and access.
# Dates are computed from the current date so the suite keeps working over time.
# Throwaway database built from the real schema. Run: perl t/survey.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Survey;
use PIMS::Calendar;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/survey.db", '', '', { RaiseError => 1, PrintError => 0 });
END { $dbh->disconnect if $dbh }
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my %u;
for my $spec (['uw', 'UNDERWRITER'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, $spec->[0], $spec->[0], $spec->[1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Survey','Sol')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'2 Inspect Lane','Surveyton','SV2 2IL','MASONRY',1960,40000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'4 Second Lane','Surveyton','SV4 4SL','FRAME',1970,30000000)}, undef, $cust);
my $prop2 = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');

# Date helpers relative to today, always working days.
my $today = PIMS::Survey::_today();
my $next_working = PIMS::Calendar::next_working_day($today, '');
my $after = PIMS::Calendar::add_working_days($today, 3, '');
my $past = '2000-01-03';
my $far = '2040-06-01';

# Working-day rule and bounds.
eval { PIMS::Survey::book($dbh, $u{uw}, $prop, $after, 'Hal Pike', '') };
ok(!$@, 'a survey on a working day is booked') or diag $@;
my $sid = $dbh->selectrow_array(q{SELECT MAX(survey_id) FROM surveys});
ok($sid, 'a survey row exists');

eval { PIMS::Calendar::is_working_day($after, '2026-99-99') };
like($@, qr/Holiday is not a real calendar date/, 'a malformed holiday list is refused by the calendar');

# The first Saturday after today, found by stepping forward a day at a time.
my $sat;
for my $n (1 .. 7) {
    my $candidate = PIMS::Calendar::from_jdn(PIMS::Calendar::jdn(split /-/, $today) + $n);
    if (PIMS::Calendar::weekday($candidate) == 6) { $sat = $candidate; last }
}
eval { PIMS::Survey::book($dbh, $u{uw}, $prop2, $sat, 'Hal Pike', '') };
like($@, qr/must be a working day/, 'a Saturday survey is refused');

eval { PIMS::Survey::book($dbh, $u{uw}, $prop2, $past, 'Hal Pike', '') };
like($@, qr/in the past|not a working day/, 'a past survey is refused');

eval { PIMS::Survey::book($dbh, $u{uw}, $prop2, $far, 'Hal Pike', '') };
like($@, qr/more than 365 days ahead|must be a working day/, 'a survey far in the future is refused');

eval { PIMS::Survey::book($dbh, $u{uw}, 99999, $after, 'Hal Pike', '') };
like($@, qr/Property not found/, 'unknown property refused');

eval { PIMS::Survey::book($dbh, $u{uw}, $prop, $after, '   ', '') };
like($@, qr/Surveyor is required/, 'blank surveyor refused');

# One booked survey per property.
eval { PIMS::Survey::book($dbh, $u{uw}, $prop, $next_working, 'Ada Lowe', '') };
like($@, qr/already booked/, 'a second booked survey on the same property is refused');

# Other property is unaffected.
my $other = PIMS::Survey::book($dbh, $u{uw}, $prop2, $next_working, 'Ada Lowe', '');
ok($other, 'a different property can be booked on the same day');

# Completing and cancelling.
eval { PIMS::Survey::complete($dbh, $u{uw}, $sid, '') };
like($@, qr/Outcome note is required/, 'completion needs an outcome note');
PIMS::Survey::complete($dbh, $u{uw}, $sid, 'Roof in fair condition; no defects noted');
my ($st, $note) = $dbh->selectrow_array(q{SELECT status, outcome_note FROM surveys WHERE survey_id = ?}, undef, $sid);
is($st, 'COMPLETED', 'survey marked completed');
like($note, qr/Roof in fair condition/, 'outcome note stored');
eval { PIMS::Survey::complete($dbh, $u{uw}, $sid, 'Again') };
like($@, qr/Only a booked survey can be completed/, 'a completed survey cannot be completed again');
eval { PIMS::Survey::cancel($dbh, $u{uw}, $sid) };
like($@, qr/Only a booked survey can be cancelled/, 'a completed survey cannot be cancelled');

PIMS::Survey::cancel($dbh, $u{uw}, $other);
is($dbh->selectrow_array(q{SELECT status FROM surveys WHERE survey_id = ?}, undef, $other), 'CANCELLED',
   'booked survey cancelled');

# Once cancelled or completed, the property can be booked again.
my $again = PIMS::Survey::book($dbh, $u{uw}, $prop2, $next_working, 'Ada Lowe', '');
ok($again, 'a property with no open booking can be booked again');

# History and day sheet.
my $hist = PIMS::Survey::for_property($dbh, $u{viewer}, $prop);
is(scalar @$hist, 1, 'property history lists its survey');
is($hist->[0]{status}, 'COMPLETED', 'history shows the completed status');
my $sheet = PIMS::Survey::day_sheet($dbh, $u{viewer}, $next_working);
is(scalar @$sheet, 1, 'day sheet lists only booked surveys for that day');
is($sheet->[0]{surveyor}, 'Ada Lowe', 'day sheet names the surveyor');
eval { PIMS::Survey::for_property($dbh, undef, $prop) };
like($@, qr/Not signed in/, 'history needs a signed-in user');

eval { PIMS::Survey::book($dbh, $u{viewer}, $prop2, $next_working, 'Ada Lowe', '') };
like($@, qr/Access denied/, 'viewer cannot book a survey');

is($dbh->selectrow_array(q{SELECT COUNT(*) FROM audit_log WHERE action LIKE 'survey.%'}), 5,
   'booking, completion and cancellation are audited');

done_testing();
