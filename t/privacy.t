#!/usr/bin/perl
# Tests for data subject requests: export contents, anonymisation refusals while contracts or
# invoices are live, the personal fields removed, financial rows kept, and documents deleted.
# Throwaway database built from the real schema. Run: perl t/privacy.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Privacy;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/priv.db", '', '', { RaiseError => 1, PrintError => 0 });
END { $dbh->disconnect if $dbh }
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my %u;
for my $spec (['admin', 'ADMIN'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, @$spec[0, 0, 1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

sub customer {
    my ($last, $first) = @_;
    $dbh->do(q{INSERT INTO customers (last_name, first_name, email, phone) VALUES (?,?,?,?)},
             undef, $last, $first, lc("$first.$last\@example.test"), '0100 555 0101');
    return $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
}
sub property {
    my ($cust) = @_;
    $dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
               VALUES (?,'77 Hill Road','Riverton','RV7 7QQ','MASONRY',1985,70000000)}, undef, $cust);
    return $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
}
sub policy {
    my ($no, $cust, $prop, $status) = @_;
    $dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
               deductible_cents, start_date, end_date) VALUES (?,?,?,?,70000000,180000,50000,'2025-01-01','2026-01-01')},
             undef, $no, $cust, $prop, $status);
    return $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
}

# Customer with a cancelled policy only: eligible.
my $eligible = customer('Quiet', 'Pat');
my $eprop = property($eligible);
policy('PRIV-OLD', $eligible, $eprop, 'CANCELLED');
$dbh->do(q{INSERT INTO documents (entity, entity_id, title, content, uploaded_by) VALUES ('CUSTOMER', ?, 'ID copy', 'synthetic text', ?)},
         undef, $eligible, $u{admin}{user_id});

# Export.
my $ex = PIMS::Privacy::export($dbh, $u{admin}, $eligible);
is($ex->{customer}{last_name}, 'Quiet', 'export includes the customer name');
is(scalar @{ $ex->{properties} }, 1, 'export includes properties');
is(scalar @{ $ex->{policies} }, 1, 'export includes policies');
is(scalar @{ $ex->{documents} }, 1, 'export includes documents');
eval { PIMS::Privacy::export($dbh, $u{viewer}, $eligible) };
like($@, qr/Access denied/, 'viewer cannot export personal data');
eval { PIMS::Privacy::export($dbh, $u{admin}, 99999) };
like($@, qr/Customer not found/, 'export of unknown customer refused');

# Refusal while a live policy exists.
my $live = customer('Busy', 'Lee');
my $lprop = property($live);
policy('PRIV-LIVE', $live, $lprop, 'BOUND');
eval { PIMS::Privacy::anonymise($dbh, $u{admin}, $live, 'Erasure request') };
like($@, qr/live policy/, 'anonymise refused while a bound policy exists');
is(PIMS::Privacy::is_anonymised($dbh, $u{viewer}, $live), 0, 'refused customer is untouched');

# Refusal while an invoice is open.
my $owing = customer('Owing', 'Ray');
my $oprop = property($owing);
my $opol = policy('PRIV-OWE', $owing, $oprop, 'CANCELLED');
$dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date, status) VALUES (?,50000,'2025-06-01','OPEN')}, undef, $opol);
eval { PIMS::Privacy::anonymise($dbh, $u{admin}, $owing, 'Erasure request') };
like($@, qr/open invoice/, 'anonymise refused while an invoice is open');

# Successful anonymisation.
my $r = PIMS::Privacy::anonymise($dbh, $u{admin}, $eligible, 'Erasure request');
is($r->{documents_removed}, 1, 'the customer document is removed');
is(PIMS::Privacy::is_anonymised($dbh, $u{viewer}, $eligible), 1, 'customer is now anonymised');
my $row = $dbh->selectrow_hashref(q{SELECT last_name, first_name, email, phone FROM customers WHERE customer_id = ?},
                                  undef, $eligible);
is($row->{last_name}, 'ANONYMISED', 'surname replaced by the placeholder');
is($row->{first_name}, "ID$eligible", 'first name replaced by an id-bearing placeholder');
ok(!defined $row->{email}, 'email removed');
ok(!defined $row->{phone}, 'phone removed');
my $prop = $dbh->selectrow_hashref(q{SELECT address, city FROM properties WHERE customer_id = ?}, undef, $eligible);
is($prop->{address}, 'ANONYMISED', 'property address removed');
is($prop->{city}, 'ANONYMISED', 'property city removed');
is($dbh->selectrow_array(q{SELECT COUNT(*) FROM policies WHERE customer_id = ?}, undef, $eligible), 1,
   'policy record kept for the financial history');
is($dbh->selectrow_array(q{SELECT COUNT(*) FROM documents WHERE entity = 'CUSTOMER' AND entity_id = ?}, undef, $eligible), 0,
   'no customer documents remain');

# Export after anonymising shows only placeholders.
my $after = PIMS::Privacy::export($dbh, $u{admin}, $eligible);
is($after->{customer}{last_name}, 'ANONYMISED', 'export after anonymising shows no surname');

# Cannot anonymise twice; reason is required.
eval { PIMS::Privacy::anonymise($dbh, $u{admin}, $eligible, 'Again') };
like($@, qr/Already anonymised/, 'second anonymisation refused');
eval { PIMS::Privacy::anonymise($dbh, $u{admin}, $owing, '   ') };
like($@, qr/Reason for anonymisation is required/, 'blank reason refused');

# Two anonymised customers coexist (the unique key is kept by the id-bearing first name).
my $second = customer('Quiet', 'Sam');
policy('PRIV-OLD2', $second, property($second), 'CANCELLED');
PIMS::Privacy::anonymise($dbh, $u{admin}, $second, 'Erasure request');
is($dbh->selectrow_array(q{SELECT COUNT(*) FROM customers WHERE last_name = 'ANONYMISED'}), 2,
   'two anonymised customers can coexist');

is($dbh->selectrow_array(q{SELECT COUNT(*) FROM audit_log WHERE action = 'privacy.anonymise'}), 2,
   'each anonymisation is audited');

done_testing();
