#!/usr/bin/perl
# Tests for premium tax: gross and net splits that always reconcile to the cent, half-up rounding,
# input bounds, and posting of tax to the ledger as a liability.
# Throwaway database built from the real schema. Run: perl t/tax.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Tax;
use PIMS::Ledger;

# Pure arithmetic first, no database needed.
my $net = PIMS::Tax::tax_on_net(100000, 1200);
is($net->{tax_cents}, 12000, 'tax on 1,000.00 net at 12% is 120.00');
is($net->{gross_cents}, 112000, 'gross is net plus tax');

my $split = PIMS::Tax::split_gross(112000, 1200);
is($split->{net_cents}, 100000, 'gross 1,120.00 splits to 1,000.00 net');
is($split->{tax_cents}, 12000, 'gross 1,120.00 carries 120.00 tax');
is($split->{net_cents} + $split->{tax_cents}, 112000, 'net and tax always sum to gross');

# Rounding is half-up: 1 cent net at 12% is 0.12 cents -> 0.
is(PIMS::Tax::tax_on_net(1, 1200)->{tax_cents}, 0, 'a fraction of a cent rounds down to zero');
# 5 cents at 50% is 2.5 cents -> 3 (half-up).
is(PIMS::Tax::tax_on_net(5, 5000)->{tax_cents}, 3, 'exact half cent rounds up');

# Reconciliation across many amounts: the gross split always adds back to gross.
my $bad = 0;
for my $g (1, 99, 1000, 4567, 99999, 1234567, 99999999) {
    for my $rate (0, 500, 1200, 2050, 5000) {
        my $s = PIMS::Tax::split_gross($g, $rate);
        $bad++ unless $s->{net_cents} + $s->{tax_cents} == $g;
        $bad++ if $s->{tax_cents} < 0 || $s->{net_cents} < 0;
    }
}
is($bad, 0, 'gross splits reconcile for every sampled amount and rate');

my $zero = PIMS::Tax::tax_on_net(100000, 0);
is($zero->{tax_cents}, 0, 'zero rate gives zero tax');

eval { PIMS::Tax::tax_on_net(100000, 5001) };
like($@, qr/between 0 and 5000/, 'rate above 50% refused');
eval { PIMS::Tax::split_gross(-5, 1200) };
like($@, qr/whole number of cents/, 'negative gross refused');
eval { PIMS::Tax::tax_on_net('12.50', 1200) };
like($@, qr/whole number of cents/, 'decimal text is refused, not silently truncated');

# Ledger posting.
my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/tax.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');

END { $dbh->disconnect if $dbh }
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});
my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
$dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES ('billing','billing','BILLING',?,?)},
         undef, $salt, $hash);
my $billing = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => 'BILLING' };
my $viewer  = { user_id => 99, role => 'VIEWER' };

is(PIMS::Tax::post_tax($dbh, $billing, 'TAX-0001', 100000, 1200, '2026-03-01'), 12000, 'tax posted');
is(PIMS::Ledger::balance($dbh, $billing, 'PREMIUM_TAX_PAYABLE', '2026-12-31'), -12000,
   'premium tax payable is a credit balance');
is(PIMS::Ledger::balance($dbh, $billing, 'RECEIVABLE', '2026-12-31'), 12000, 'receivable raised for the tax');
is(PIMS::Tax::post_tax($dbh, $billing, 'TAX-ZERO', 100000, 0, '2026-03-01'), 0, 'zero rate posts nothing');
is($dbh->selectrow_array(q{SELECT COUNT(*) FROM ledger_journals WHERE journal_ref = 'TAX-ZERO'}), 0,
   'zero-rate tax leaves no journal');

eval { PIMS::Tax::post_tax($dbh, $billing, 'TAX-0001', 100000, 1200, '2026-03-02') };
ok($@, 'duplicate tax reference refused');
eval { PIMS::Tax::post_tax($dbh, $viewer, 'TAX-VIEW', 100000, 1200, '2026-03-02') };
like($@, qr/Access denied/, 'viewer cannot post tax');

done_testing();
