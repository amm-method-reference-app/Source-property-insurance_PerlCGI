#!/usr/bin/perl
# Tests for the quote worksheet (must agree with the quote), duplicate-customer matching, and the
# audit export. Throwaway database built from the real schema. Run: perl t/worksheet_audit.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Config;
use PIMS::Security;
use PIMS::Policy;
use PIMS::Customer;
use PIMS::Worksheet;
use PIMS::Matching;
use PIMS::AuditExport;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/ws.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});
for my $row (['BASE_RATE_BP', '', 0, 35], ['CONSTRUCTION_PCT', 'MASONRY', 0, 100], ['CONSTRUCTION_PCT', 'FRAME', 0, 130],
             ['CONSTRUCTION_PCT', 'STEEL', 0, 90], ['AGE_PCT', 'age', 0, 100], ['AGE_PCT', 'age', 21, 110], ['AGE_PCT', 'age', 51, 120]) {
    $dbh->do(q{INSERT INTO rating_factors (factor_type, factor_key, min_value, value) VALUES (?,?,?,?)}, undef, @$row);
}
my $cfg = PIMS::Config->load;

my %u;
for my $spec (['admin', 'ADMIN'], ['viewer', 'VIEWER'], ['uw', 'UNDERWRITER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, $spec->[0], $spec->[0], $spec->[1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

# ---- Worksheet agrees with the quote ----
my $cust = PIMS::Customer::create_customer($dbh, $u{admin}, last_name => 'Sheet', first_name => 'Sam');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'4 Sheet St','Testville','SH4 4ET','FRAME',1980,80000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
my $q = PIMS::Policy::quote($dbh, $u{admin}, property_id => $prop, sum_insured => '400000.00', deductible => '250',
                            start_date => '2026-01-01', end_date => '2027-01-01', cfg => $cfg);
my $ws = PIMS::Worksheet::for_property($dbh, $u{viewer}, $prop, '400000.00', (localtime)[5] + 1900);
is($ws->{premium_cents}, $q->{premium_cents}, 'worksheet premium equals the quoted premium');
is(scalar @{ $ws->{steps} }, 4, 'worksheet shows four steps');
like($ws->{steps}[2]{step}, qr/Construction FRAME at 130%/, 'construction step names the factor');
ok(!eval { PIMS::Worksheet::for_property($dbh, $u{viewer}, $prop, '900000000.00', 2026); 1 }, 'sum insured above replacement value refused');
ok(!eval { PIMS::Worksheet::for_property($dbh, $u{viewer}, 99999, '1000.00', 2026); 1 }, 'unknown property refused');
ok(!eval { PIMS::Worksheet::for_property($dbh, $u{viewer}, $prop, '1000.00', 1700); 1 }, 'year before 1800 refused');
ok(!eval { PIMS::Worksheet::for_property($dbh, { user_id => 9, role => 'NOBODY' }, $prop, '1000.00', 2026); 1 }, 'unknown role refused');

# ---- Duplicate matching ----
PIMS::Customer::create_customer($dbh, $u{admin}, last_name => "O'Brien", first_name => 'Pat', email => 'pat@example.test');
PIMS::Customer::create_customer($dbh, $u{admin}, last_name => 'OBrien', first_name => 'PAT', email => 'other@example.test');
PIMS::Customer::create_customer($dbh, $u{admin}, last_name => 'Unique', first_name => 'Una', email => 'shared@example.test');
PIMS::Customer::create_customer($dbh, $u{admin}, last_name => 'Different', first_name => 'Dan', email => 'shared@example.test');
is(PIMS::Matching::normalise_name("O'Brien"), 'obrien', 'apostrophes are ignored');
is(PIMS::Matching::normalise_name('  Ann-Marie '), 'annmarie', 'spaces and hyphens are ignored');
my $pairs = PIMS::Matching::candidate_pairs($dbh, $u{viewer}, 100);
my @names = grep { $_->{reason} eq 'same name' } @$pairs;
is(scalar @names, 1, "O'Brien and OBrien are one same-name pair");
my @emails = grep { $_->{reason} eq 'same email' } @$pairs;
is(scalar @emails, 1, 'customers sharing an email are paired');
my $lim = PIMS::Matching::candidate_pairs($dbh, $u{viewer}, 1);
is(scalar @$lim, 1, 'pair list respects the limit');
ok(!eval { PIMS::Matching::candidate_pairs($dbh, $u{viewer}, 0); 1 }, 'zero limit refused');
ok(!eval { PIMS::Matching::candidate_pairs($dbh, { user_id => 9, role => 'NOBODY' }, 10); 1 }, 'unknown role refused');
is($dbh->selectrow_array(q{SELECT COUNT(*) FROM customers}), 5, 'matching never merges or deletes customers');

# ---- Audit export ----
my $csv = PIMS::AuditExport::export_csv($dbh, $u{admin}, limit => 50);
my @lines = split /\r\n/, $csv;
is($lines[0], 'When,User,Action,Entity,EntityId,Outcome', 'audit export header');
ok(scalar @lines > 2, 'audit export has rows');
like($csv, qr/customer\.create/, 'audit export includes customer creation');
my $only_ok = PIMS::AuditExport::export_csv($dbh, $u{admin}, outcome => 'OK', limit => 500);
unlike($only_ok, qr/,DENIED,/, 'outcome filter excludes other outcomes');
ok(!eval { PIMS::AuditExport::export_csv($dbh, $u{viewer}, limit => 10); 1 }, 'viewer cannot export the audit log');
ok(!eval { PIMS::AuditExport::export_csv($dbh, $u{admin}, limit => 6000); 1 }, 'export above the row cap refused');
ok(!eval { PIMS::AuditExport::export_csv($dbh, $u{admin}, entity => "x; DROP", limit => 10); 1 }, 'hostile entity filter refused');
ok(!eval { PIMS::AuditExport::export_csv($dbh, $u{admin}, outcome => 'MAYBE', limit => 10); 1 }, 'unknown outcome filter refused');

$dbh->disconnect;
done_testing();
