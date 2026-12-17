package PIMS::Fees;
# Administration fees. A fee is charged for a service outside the premium: an endorsement, a
# duplicate schedule, a returned payment. Each fee is a fixed amount from a fee schedule kept in the
# lookups table (category 'FEE'), so a change of price is a data change, not a code change. A fee
# is raised as an invoice on the policy and posted to the ledger as fee income.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Money;
use PIMS::Validate qw(required_text iso_date);
use PIMS::Audit;
use PIMS::DB;
use PIMS::Ledger;

# Fee codes and their default amounts, used to seed the lookups table.
# Amounts are in whole cents: 150000 is 1,500.00.
our %DEFAULT_FEES = (
    DUPLICATE_SCHEDULE  => 150000,
    RETURNED_PAYMENT    => 250000,
    ENDORSEMENT_ADMIN   => 100000,
);

# Amount for a fee code from the lookups table, in cents. Dies for an unknown code.
sub fee_amount {
    my ($dbh, $code) = @_;
    my ($label) = $dbh->selectrow_array(
        q{SELECT label FROM lookups WHERE category = 'FEE' AND code = ?}, undef, $code // '');
    die "Unknown fee code '" . ($code // '') . "'\n" unless defined $label;
    return PIMS::Money::parse_cents($label);
}

# Installs the default fee schedule. Existing fee codes are left alone, so a price set by an
# administrator is never overwritten by a re-run.
sub install_schedule {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    my $added = 0;
    for my $code (sort keys %DEFAULT_FEES) {
        my $exists = $dbh->selectrow_array(
            q{SELECT COUNT(*) FROM lookups WHERE category = 'FEE' AND code = ?}, undef, $code);
        next if $exists;
        my $cents = $DEFAULT_FEES{$code};
        $dbh->do(q{INSERT INTO lookups (category, code, label) VALUES ('FEE', ?, ?)},
                 undef, $code, PIMS::Money::format_cents($cents));
        $added++;
    }
    return $added;
}

# Raises a fee on a bound or cancelled policy: invoice it, then post fee income to the ledger.
# Returns the invoice id. The invoice and the ledger journal succeed or fail together.
sub charge {
    my ($dbh, $user, $policy_id, $code, $due_on, $posted_on) = @_;
    PIMS::Security::authorize($user, 'billing.write');
    my $due = iso_date('Due date', $due_on);
    my $posted = iso_date('Posting date', $posted_on);
    my $pol = $dbh->selectrow_hashref(
        q{SELECT policy_id, status FROM policies WHERE policy_id = ?}, undef, $policy_id);
    die "Policy not found\n" unless $pol;
    die "Fees can only be charged on a bound or cancelled policy\n"
        unless $pol->{status} eq 'BOUND' || $pol->{status} eq 'CANCELLED';
    my $cents = fee_amount($dbh, $code);
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date) VALUES (?,?,?)},
                 undef, $policy_id, $cents, $due);
        my $inv = $dbh->last_insert_id(undef, undef, 'invoices', 'invoice_id');
        PIMS::Ledger::post($dbh, $user, "FEE-$inv", "Admin fee $code", $posted, [
            { account => 'RECEIVABLE', debit  => $cents },
            { account => 'FEE_INCOME', credit => $cents },
        ]);
        PIMS::Audit::record($dbh, $user->{user_id}, 'fee.charge', 'invoice', $inv);
        return $inv;
    });
}

# Total fee income over a period, from the ledger, so the figure always matches the postings.
sub fee_income {
    my ($dbh, $user, $as_of) = @_;
    return PIMS::Ledger::balance($dbh, $user, 'FEE_INCOME', $as_of) * -1;
}

1;
