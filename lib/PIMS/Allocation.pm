package PIMS::Allocation;
# Lump-sum payment allocation. A customer often sends one payment covering several invoices. This
# module spreads that amount across the customer's open invoices, oldest due date first, and records
# each piece with PIMS::Billing::record_payment, so the existing balance and overpayment rules apply
# to every piece. The whole allocation is one transaction: if any piece fails, nothing is recorded.
# Any amount left after every open invoice is settled is refused rather than held as credit.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Money;
use PIMS::Billing;
use PIMS::DB;

# Open invoices for a customer, oldest due first, with the balance still owed on each.
sub open_invoices {
    my ($dbh, $user, $customer_id) = @_;
    PIMS::Security::authorize($user, 'billing.pay');
    my $rows = $dbh->selectall_arrayref(
        q{SELECT i.invoice_id, i.due_date, i.amount_cents,
                 i.amount_cents - COALESCE((SELECT SUM(pm.amount_cents) FROM payments pm
                                            WHERE pm.invoice_id = i.invoice_id), 0) AS owed_cents
          FROM invoices i JOIN policies p ON p.policy_id = i.policy_id
          WHERE p.customer_id = ? AND i.status = 'OPEN'
          ORDER BY i.due_date, i.invoice_id}, { Slice => {} }, $customer_id);
    return [ grep { $_->{owed_cents} > 0 } @$rows ];
}

# Plan the split without writing: returns the pieces { invoice_id, amount_cents } and any unallocated.
sub plan {
    my ($invoices, $amount_cents) = @_;
    die "Amount must be a positive whole number of cents\n"
        unless defined $amount_cents && $amount_cents =~ /^\d+$/ && $amount_cents > 0;
    my $left = $amount_cents;
    my @pieces;
    for my $inv (@$invoices) {
        last if $left <= 0;
        my $take = $left < $inv->{owed_cents} ? $left : $inv->{owed_cents};
        push @pieces, { invoice_id => $inv->{invoice_id}, amount_cents => $take };
        $left -= $take;
    }
    return { pieces => \@pieces, unallocated_cents => $left };
}

# Allocates a lump sum across a customer's open invoices. Refuses any amount that exceeds the total
# owed, so there is never an unapplied remainder. Records every piece in one transaction.
sub allocate {
    my ($dbh, $user, $customer_id, $amount_text) = @_;
    PIMS::Security::authorize($user, 'billing.pay');
    my $amount = PIMS::Money::parse_cents($amount_text);
    my $invoices = open_invoices($dbh, $user, $customer_id);
    die "Customer has no open invoices\n" unless @$invoices;
    my $total_owed = 0;
    $total_owed += $_->{owed_cents} for @$invoices;
    die "Amount " . PIMS::Money::format_cents($amount) . " is more than the total owed of "
        . PIMS::Money::format_cents($total_owed) . "\n" if $amount > $total_owed;
    my $p = plan($invoices, $amount);
    return PIMS::DB::transact($dbh, sub {
        my @applied;
        for my $piece (@{ $p->{pieces} }) {
            PIMS::Billing::record_payment($dbh, $user, $piece->{invoice_id},
                                          PIMS::Money::format_cents($piece->{amount_cents}));
            push @applied, $piece;
        }
        return { applied => \@applied, total_cents => $amount };
    });
}

1;
