#!/usr/bin/perl
# Tests for the CSV customer import: CSV parsing (quotes, doubled quotes, CRLF), header rules,
# dry run writes nothing, confirmed run creates only valid rows, per-row rejection does not stop the
# rest, duplicates against the database and within the file, and the row limit.
# Throwaway database built from the real schema. Run: perl t/import.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Import;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/imp.db", '', '', { RaiseError => 1, PrintError => 0 });
END { $dbh->disconnect if $dbh }
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
$dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES ('underw','underw','UNDERWRITER',?,?)},
         undef, $salt, $hash);
my $uw = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => 'UNDERWRITER' };
my $viewer = { user_id => 99, role => 'VIEWER' };

# Existing customer, so a matching import row is a duplicate.
$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Existing','Ellen')});

# CSV parsing.
my $rows = PIMS::Import::parse_csv(qq{a,b\n"Smith, Jo",Jo\r\n"A ""Q"" B",Zed\n});
is(scalar @$rows, 3, 'three rows parsed including header');
is($rows->[1][0], 'Smith, Jo', 'quoted field keeps its comma');
is($rows->[2][0], 'A "Q" B', 'doubled quotes become one quote');
is($rows->[1][1], 'Jo', 'CRLF line ending handled');
eval { PIMS::Import::parse_csv(qq{a,b\n"open,1\n}) };
like($@, qr/Unterminated quoted field/, 'unterminated quote refused');
eval { PIMS::Import::parse_csv("   \n") };
like($@, qr/empty/, 'blank file refused');

my $text = <<'CSV';
last_name,first_name,email,phone
Brook,Maya,maya@example.test,0100 111 222
,NoSurname,,
Okafor,Tom,not-an-email,
Existing,Ellen,,
Brook,Maya,,
"Wu, Li",Li,li@example.test,
CSV

# Dry run: nothing written.
my $before = $dbh->selectrow_array('SELECT COUNT(*) FROM customers');
my $dry = PIMS::Import::run($dbh, $uw, $text);
is($dry->{confirmed}, 0, 'dry run is not confirmed');
is($dbh->selectrow_array('SELECT COUNT(*) FROM customers'), $before, 'dry run writes no customers');
is($dry->{rows}[0]{status}, 'WOULD CREATE', 'valid row previewed as would create');
is($dry->{rows}[1]{status}, 'REJECTED', 'row without a surname rejected in preview');
like($dry->{rows}[1]{message}, qr/Last name is required/, 'missing surname message');
like($dry->{rows}[2]{message}, qr/Email looks invalid/, 'bad email message');
like($dry->{rows}[3]{message}, qr/Possible duplicate of customer/, 'existing customer flagged in preview');
like($dry->{rows}[3]{message}, qr/Possible duplicate of customer/, 'existing customer flagged');
is($dry->{rows}[4]{status}, 'REJECTED', 'second Brook in the file is rejected in the preview');
like($dry->{rows}[4]{message}, qr/earlier in this file/, 'in-file duplicate is named as such');
is($dry->{rows}[5]{status}, 'WOULD CREATE', 'a later valid row is still previewed as valid');
is($dry->{created}, 0, 'dry run reports no creations');
is($dry->{rejected}, 4, 'dry run counts four rejections');

# Confirmed run: creates only valid rows, and skips the rest without stopping.
my $conf = PIMS::Import::run($dbh, $uw, $text, confirm => 1);
is($conf->{confirmed}, 1, 'confirmed run is flagged');
is($conf->{created}, 2, 'two valid rows created');
is($conf->{rows}[0]{status}, 'CREATED', 'first valid row created');
is($conf->{rows}[1]{status}, 'REJECTED', 'missing surname rejected in confirmed run');
is($conf->{rows}[2]{status}, 'REJECTED', 'bad email rejected in confirmed run');
is($conf->{rows}[5]{status}, 'CREATED', 'valid row after rejections still created');
is($conf->{rows}[4]{status}, 'REJECTED', 'duplicate within the file rejected on the confirmed run too');
is($dbh->selectrow_array(q{SELECT COUNT(*) FROM customers WHERE last_name = 'Brook'}), 1,
   'the same name appears once in the database');
is($dbh->selectrow_array(q{SELECT last_name FROM customers WHERE last_name = 'Wu, Li'}), 'Wu, Li',
   'quoted surname with a comma is stored as one name');
is($dbh->selectrow_array(q{SELECT COUNT(*) FROM audit_log WHERE action = 'import.confirm'}), 1,
   'confirmed import audited once');

# Header rules.
eval { PIMS::Import::run($dbh, $uw, "name,email\nX,y\n") };
like($@, qr/must include 'last_name'/, 'header without last_name refused');
eval { PIMS::Import::run($dbh, $uw, "last_name,first_name\n") };
like($@, qr/no data rows/, 'header with no data rows refused');

# Row limit.
my $big = "last_name,first_name\n" . join('', map { "L$_,F$_\n" } 1 .. ($PIMS::Import::MAX_ROWS + 1));
eval { PIMS::Import::run($dbh, $uw, $big) };
like($@, qr/split the file/, 'too many rows refused');

# Access.
eval { PIMS::Import::run($dbh, $viewer, $text) };
like($@, qr/Access denied/, 'viewer cannot import');

done_testing();
