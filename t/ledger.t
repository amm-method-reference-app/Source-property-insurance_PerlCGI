#!/usr/bin/perl
# Tests for the double-entry ledger: balanced posting, rejection of unbalanced or malformed
# journals, atomic rollback on failure, balances, trial balance and date-range listing.
# Throwaway database built from the real schema. Run: perl t/ledger.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Ledger;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/ledger.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');

END { $dbh->disconnect if $dbh }
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
$dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
         undef, 'billing', 'billing', 'BILLING', $salt, $hash);
my $billing = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => 'BILLING' };
my $viewer  = { user_id => 99, role => 'VIEWER' };

my $pay = PIMS::Ledger::post_payment($dbh, $billing, 'PAY-0001', 150000, '2026-03-10');
ok($pay, 'payment journal posted');
my $prem = PIMS::Ledger::post_premium($dbh, $billing, 'INV-0001', 250000, '2026-03-01');
ok($prem, 'premium journal posted');
my $claim = PIMS::Ledger::post_claim_payment($dbh, $billing, 'CLM-0001', 40000, '2026-04-02');
ok($claim, 'claim payment journal posted');

is(PIMS::Ledger::balance($dbh, $billing, 'CASH', '2026-12-31'), 110000, 'cash balance is receipts less claim payment');
is(PIMS::Ledger::balance($dbh, $billing, 'RECEIVABLE', '2026-12-31'), 100000, 'receivable is premium less payment');
is(PIMS::Ledger::balance($dbh, $billing, 'CASH', '2026-03-09'), 0, 'balance respects the as-of date');
is(PIMS::Ledger::balance($dbh, $billing, 'PREMIUM_INCOME', '2026-12-31'), -250000, 'income is a credit balance');

my $tb = PIMS::Ledger::trial_balance($dbh, $billing, '2026-12-31');
is($tb->{balanced}, 1, 'trial balance agrees debits and credits');
is($tb->{total_debit}, $tb->{total_credit}, 'total debits equal total credits');
is(scalar @{ $tb->{rows} }, 8, 'trial balance lists the full chart of accounts');

my $list = PIMS::Ledger::journals_between($dbh, $billing, '2026-01-01', '2026-12-31');
is(scalar @$list, 3, 'three journals in range');
is($list->[0]{journal_ref}, 'CLM-0001', 'newest journal first');
is($list->[0]{total_cents}, 40000, 'journal total is the debit total');
is(scalar @{ PIMS::Ledger::journals_between($dbh, $billing, '2027-01-01', '2027-12-31') }, 0, 'empty range returns no journals');

eval { PIMS::Ledger::journals_between($dbh, $billing, '2026-12-31', '2026-01-01') };
like($@, qr/From date is after To date/, 'reversed date range refused');

# Rejections: each must leave no journal and no lines behind.
my $before = $dbh->selectrow_array('SELECT COUNT(*) FROM ledger_lines');
my %bad = (
    'unbalanced' => [ [ { account => 'CASH', debit => 100 }, { account => 'RECEIVABLE', credit => 90 } ], qr/does not balance/ ],
    'both sides' => [ [ { account => 'CASH', debit => 100, credit => 100 }, { account => 'RECEIVABLE', credit => 100 } ], qr/not both or neither/ ],
    'neither'    => [ [ { account => 'CASH' }, { account => 'RECEIVABLE', credit => 0 } ], qr/not both or neither/ ],
    'bad account'=> [ [ { account => 'BOGUS', debit => 100 }, { account => 'RECEIVABLE', credit => 100 } ], qr/Unknown ledger account/ ],
    'one line'   => [ [ { account => 'CASH', debit => 100 } ], qr/at least two lines/ ],
);
for my $name (sort keys %bad) {
    my ($lines, $re) = @{ $bad{$name} };
    eval { PIMS::Ledger::post($dbh, $billing, "BAD-$name", 'Bad journal', '2026-05-01', $lines) };
    like($@, $re, "rejects $name journal");
}
is($dbh->selectrow_array('SELECT COUNT(*) FROM ledger_lines'), $before, 'rejected journals left no lines');
is($dbh->selectrow_array(q{SELECT COUNT(*) FROM ledger_journals WHERE journal_ref LIKE 'BAD-%'}), 0,
   'rejected journals left no headers');

# Duplicate reference is refused and rolls back cleanly.
eval { PIMS::Ledger::post_payment($dbh, $billing, 'PAY-0001', 100, '2026-03-11') };
ok($@, 'duplicate journal reference refused');
is($dbh->selectrow_array('SELECT COUNT(*) FROM ledger_lines'), $before, 'duplicate left no extra lines');

# Authorisation: a viewer cannot post.
eval { PIMS::Ledger::post_payment($dbh, $viewer, 'PAY-VIEW', 100, '2026-03-12') };
like($@, qr/Access denied/, 'viewer cannot post a journal');

# Amount validation on the standard entries.
eval { PIMS::Ledger::post_premium($dbh, $billing, 'INV-ZERO', 0, '2026-03-12') };
like($@, qr/must be positive/, 'zero premium refused');

# Audit trail: each successful post has an audit row.
is($dbh->selectrow_array(q{SELECT COUNT(*) FROM audit_log WHERE action = 'ledger.post'}), 3,
   'three successful posts audited');

# Schema guard: the account CHECK rejects an account outside the chart.
eval { $dbh->do(q{INSERT INTO ledger_lines (journal_id, account, debit_cents, credit_cents) VALUES (1,'OTHER',1,0)}) };
ok($@, 'schema rejects an account outside the chart');

done_testing();
