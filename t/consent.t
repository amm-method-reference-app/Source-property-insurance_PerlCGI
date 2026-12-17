#!/usr/bin/perl
# Tests for marketing consent: no record means no consent, the latest record per channel decides,
# channels are independent, the marketing gate refuses without consent, the reachable list matches
# the current state, history is kept in order, and validation and access hold.
# Throwaway database built from the real schema. Run: perl t/consent.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Consent;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/consent.db", '', '', { RaiseError => 1, PrintError => 0 });
END { $dbh->disconnect if $dbh }
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
$dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES ('cust','cust','CLAIMS',?,?)},
         undef, $salt, $hash);
my $staff = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => 'CLAIMS' };
my $viewer = { user_id => 99, role => 'VIEWER' };

sub customer {
    my ($last, $first) = @_;
    $dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES (?,?)}, undef, $last, $first);
    return $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
}
my $ann = customer('Consent', 'Ann');
my $ben = customer('Consent', 'Ben');
my $cal = customer('Consent', 'Cal');

# No record means no consent on any channel.
is(PIMS::Consent::granted($dbh, $staff, $ann, 'EMAIL'), 0, 'no record means no email consent');
is_deeply(PIMS::Consent::status($dbh, $staff, $ann), { EMAIL => 0, POST => 0, PHONE => 0 },
          'a new customer has no consent on any channel');

# Grant, then withdraw: the latest record decides.
PIMS::Consent::record($dbh, $staff, $ann, 'EMAIL', 1, '2026-01-10');
is(PIMS::Consent::granted($dbh, $staff, $ann, 'EMAIL'), 1, 'a grant is in force');
PIMS::Consent::record($dbh, $staff, $ann, 'EMAIL', 0, '2026-02-01');
is(PIMS::Consent::granted($dbh, $staff, $ann, 'EMAIL'), 0, 'a later withdrawal overrides the grant');
PIMS::Consent::record($dbh, $staff, $ann, 'EMAIL', 1, '2026-03-01');
is(PIMS::Consent::granted($dbh, $staff, $ann, 'EMAIL'), 1, 'granting again restores consent');

# Channels are independent.
PIMS::Consent::record($dbh, $staff, $ann, 'POST', 0, '2026-03-02');
is(PIMS::Consent::granted($dbh, $staff, $ann, 'EMAIL'), 1, 'withdrawing post does not affect email');
is(PIMS::Consent::granted($dbh, $staff, $ann, 'PHONE'), 0, 'phone is untouched and stays without consent');

# Marketing gate.
ok(PIMS::Consent::require_for_marketing($dbh, $staff, $ann, 'EMAIL'), 'marketing allowed with email consent');
eval { PIMS::Consent::require_for_marketing($dbh, $staff, $ann, 'POST') };
like($@, qr/No marketing consent on channel POST/, 'marketing refused without post consent');
eval { PIMS::Consent::require_for_marketing($dbh, $staff, $ben, 'PHONE') };
like($@, qr/No marketing consent on channel PHONE/, 'a customer who never consented is refused');

# Reachable list.
PIMS::Consent::record($dbh, $staff, $ben, 'EMAIL', 1, '2026-01-05');
PIMS::Consent::record($dbh, $staff, $ben, 'EMAIL', 0, '2026-01-06');
PIMS::Consent::record($dbh, $staff, $cal, 'EMAIL', 1, '2026-01-07');
my $reach = PIMS::Consent::reachable($dbh, $staff, 'EMAIL');
is_deeply($reach, [ sort { $a <=> $b } $ann, $cal ], 'reachable lists customers granted by email now');
ok(!(grep { $_ == $ben } @$reach), 'a customer who withdrew is not reachable');
is_deeply(PIMS::Consent::reachable($dbh, $staff, 'PHONE'), [], 'nobody is reachable by phone');

# History is kept in order, including withdrawals.
my $hist = PIMS::Consent::history($dbh, $staff, $ann);
is(scalar @$hist, 4, 'all four of the customer\'s records are kept');
is($hist->[0]{granted}, 1, 'history starts with the first grant');
is($hist->[1]{granted}, 0, 'history keeps the withdrawal');
is($hist->[-1]{channel}, 'POST', 'the last record is the most recent (the post withdrawal)');

# Validation.
eval { PIMS::Consent::record($dbh, $staff, $ann, 'SMS', 1, '2026-04-01') };
like($@, qr/Channel must be one of/, 'unknown channel refused');
eval { PIMS::Consent::record($dbh, $staff, $ann, 'EMAIL', 'yes', '2026-04-01') };
like($@, qr/Granted must be 1 \(yes\) or 0 \(no\)/, 'a non-binary grant value is refused');
eval { PIMS::Consent::record($dbh, $staff, $ann, 'EMAIL', 1, '2026-02-30') };
like($@, qr/not a real calendar date/, 'an impossible date is refused');
eval { PIMS::Consent::record($dbh, $staff, 99999, 'EMAIL', 1, '2026-04-01') };
like($@, qr/Customer not found/, 'consent for an unknown customer refused');

# Access: viewer may read but not record.
eval { PIMS::Consent::record($dbh, $viewer, $ann, 'EMAIL', 0, '2026-04-02') };
like($@, qr/Access denied/, 'viewer cannot record consent');
is(PIMS::Consent::granted($dbh, $viewer, $ann, 'EMAIL'), 1, 'viewer can read consent');

is($dbh->selectrow_array(q{SELECT COUNT(*) FROM audit_log WHERE action LIKE 'consent.%'}), 7,
   'each saved change is audited, and refused changes are not');

done_testing();
