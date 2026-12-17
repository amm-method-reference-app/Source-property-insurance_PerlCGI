package PIMS::Ledger;
# Double-entry general ledger. Every business event that moves money posts a journal whose debit
# and credit lines must balance to the cent. Journals are written atomically with one audit entry.
# Accounts are a fixed chart: cash, receivables, premium income, claims expense, refunds payable
# and commission expense. Balances are derived from lines, never stored.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Money;
use PIMS::Validate qw(required_text iso_date);
use PIMS::Audit;
use PIMS::DB;

our @ACCOUNTS = qw(CASH RECEIVABLE PREMIUM_INCOME CLAIMS_EXPENSE REFUNDS_PAYABLE COMMISSION_EXPENSE PREMIUM_TAX_PAYABLE FEE_INCOME);
my %ACCOUNT_OK = map { $_ => 1 } @ACCOUNTS;

# Post a balanced journal. $lines is an arrayref of { account, debit => cents, credit => cents }.
# Each line must carry exactly one of debit or credit, and debits must equal credits.
sub post {
    my ($dbh, $user, $ref, $description, $posted_on, $lines) = @_;
    PIMS::Security::authorize($user, 'billing.write');
    my $r = required_text('Journal reference', $ref, 40);
    my $d = required_text('Journal description', $description, 200);
    my $date = iso_date('Posting date', $posted_on);
    die "A journal needs at least two lines\n" unless ref $lines eq 'ARRAY' && @$lines >= 2;

    my ($debit_total, $credit_total) = (0, 0);
    for my $l (@$lines) {
        die "Unknown ledger account '" . ($l->{account} // '') . "'\n" unless $ACCOUNT_OK{ $l->{account} // '' };
        my ($dr, $cr) = (int($l->{debit} // 0), int($l->{credit} // 0));
        die "Each line needs a debit or a credit, not both or neither\n" unless ($dr > 0) xor ($cr > 0);
        die "Amounts must be positive whole cents\n" if $dr < 0 || $cr < 0;
        $debit_total += $dr;
        $credit_total += $cr;
    }
    die "Journal does not balance: debits " . PIMS::Money::format_cents($debit_total)
      . " against credits " . PIMS::Money::format_cents($credit_total) . "\n"
        unless $debit_total == $credit_total;

    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO ledger_journals (journal_ref, description, posted_on, user_id) VALUES (?,?,?,?)},
                 undef, $r, $d, $date, $user->{user_id});
        my $jid = $dbh->last_insert_id(undef, undef, 'ledger_journals', 'journal_id');
        my $ins = $dbh->prepare(q{INSERT INTO ledger_lines (journal_id, account, debit_cents, credit_cents) VALUES (?,?,?,?)});
        for my $l (@$lines) {
            $ins->execute($jid, $l->{account}, int($l->{debit} // 0), int($l->{credit} // 0));
        }
        PIMS::Audit::record($dbh, $user->{user_id}, 'ledger.post', 'journal', $jid);
        return $jid;
    });
}

# Balance of one account: debits less credits (a positive number means a debit balance).
sub balance {
    my ($dbh, $user, $account, $as_of) = @_;
    PIMS::Security::authorize($user, 'report.read');
    die "Unknown ledger account\n" unless $ACCOUNT_OK{ $account // '' };
    my $date = iso_date('As-of date', $as_of);
    my ($dr, $cr) = $dbh->selectrow_array(
        q{SELECT COALESCE(SUM(l.debit_cents),0), COALESCE(SUM(l.credit_cents),0)
          FROM ledger_lines l JOIN ledger_journals j ON j.journal_id = l.journal_id
          WHERE l.account = ? AND j.posted_on <= ?}, undef, $account, $date);
    return $dr - $cr;
}

# Trial balance: every account with its debit total, credit total and net balance, plus a
# check that total debits equal total credits across the whole ledger.
sub trial_balance {
    my ($dbh, $user, $as_of) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $date = iso_date('As-of date', $as_of);
    my $rows = $dbh->selectall_arrayref(
        q{SELECT l.account, COALESCE(SUM(l.debit_cents),0) AS dr, COALESCE(SUM(l.credit_cents),0) AS cr
          FROM ledger_lines l JOIN ledger_journals j ON j.journal_id = l.journal_id
          WHERE j.posted_on <= ? GROUP BY l.account}, { Slice => {} }, $date);
    my %by = map { $_->{account} => $_ } @$rows;
    my (@out, $tdr, $tcr);
    for my $a (@ACCOUNTS) {
        my $r = $by{$a} || { dr => 0, cr => 0 };
        push @out, { account => $a, debit => $r->{dr}, credit => $r->{cr}, net => $r->{dr} - $r->{cr} };
        $tdr += $r->{dr};
        $tcr += $r->{cr};
    }
    return { rows => \@out, total_debit => $tdr // 0, total_credit => $tcr // 0,
             balanced => (($tdr // 0) == ($tcr // 0)) ? 1 : 0 };
}

# Journals posted in a date range, newest first, with their line totals.
sub journals_between {
    my ($dbh, $user, $from, $to) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my ($f, $t) = (iso_date('From date', $from), iso_date('To date', $to));
    die "From date is after To date\n" if $f gt $t;
    return $dbh->selectall_arrayref(
        q{SELECT j.journal_id, j.journal_ref, j.description, j.posted_on,
                 COALESCE(SUM(l.debit_cents),0) AS total_cents
          FROM ledger_journals j JOIN ledger_lines l ON l.journal_id = j.journal_id
          WHERE j.posted_on BETWEEN ? AND ?
          GROUP BY j.journal_id ORDER BY j.posted_on DESC, j.journal_id DESC}, { Slice => {} }, $f, $t);
}

# Posts the standard entry for a customer payment: cash in, receivable cleared.
sub post_payment {
    my ($dbh, $user, $ref, $amount_cents, $posted_on) = @_;
    die "Payment amount must be positive\n" unless $amount_cents > 0;
    return post($dbh, $user, $ref, 'Customer payment received', $posted_on, [
        { account => 'CASH',       debit  => $amount_cents },
        { account => 'RECEIVABLE', credit => $amount_cents },
    ]);
}

# Posts the standard entry for a premium invoice: receivable raised, income recognised.
sub post_premium {
    my ($dbh, $user, $ref, $amount_cents, $posted_on) = @_;
    die "Premium amount must be positive\n" unless $amount_cents > 0;
    return post($dbh, $user, $ref, 'Premium invoiced', $posted_on, [
        { account => 'RECEIVABLE',     debit  => $amount_cents },
        { account => 'PREMIUM_INCOME', credit => $amount_cents },
    ]);
}

# Posts a claim payment: claims expense against cash.
sub post_claim_payment {
    my ($dbh, $user, $ref, $amount_cents, $posted_on) = @_;
    die "Claim payment amount must be positive\n" unless $amount_cents > 0;
    return post($dbh, $user, $ref, 'Claim payment', $posted_on, [
        { account => 'CLAIMS_EXPENSE', debit  => $amount_cents },
        { account => 'CASH',           credit => $amount_cents },
    ]);
}

1;
