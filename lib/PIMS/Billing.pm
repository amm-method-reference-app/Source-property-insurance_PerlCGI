package PIMS::Billing;
# Invoices, payments and balances. Amounts are integer cents; a payment cannot exceed the open balance.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Money;
use PIMS::DB;

sub raise_invoice {
    my ($dbh, $user, $policy_id, $amount_text, $due) = @_;
    PIMS::Security::authorize($user, 'billing.write');
    my $cents = PIMS::Money::parse_cents($amount_text);
    die "Invoice amount must be positive\n" unless $cents > 0;
    die "Due date must be YYYY-MM-DD\n" unless ($due // '') =~ /^\d{4}-\d{2}-\d{2}$/;
    my $pol = $dbh->selectrow_array(q{SELECT status FROM policies WHERE policy_id = ?}, undef, $policy_id);
    die "Policy not found\n" unless defined $pol;
    die "Invoices can only be raised on BOUND policies\n" unless $pol eq 'BOUND';
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date) VALUES (?,?,?)},
                 undef, $policy_id, $cents, $due);
        my $id = $dbh->last_insert_id(undef, undef, 'invoices', 'invoice_id');
        PIMS::Audit::record($dbh, $user->{user_id}, 'invoice.raise', 'invoice', $id);
        return $id;
    });
}

sub balance {
    my ($dbh, $invoice_id) = @_;
    my ($amount) = $dbh->selectrow_array(q{SELECT amount_cents FROM invoices WHERE invoice_id = ?}, undef, $invoice_id);
    die "Invoice not found\n" unless defined $amount;
    my ($paid) = $dbh->selectrow_array(q{SELECT COALESCE(SUM(amount_cents),0) FROM payments WHERE invoice_id = ?},
                                       undef, $invoice_id);
    return $amount - $paid;
}

sub record_payment {
    my ($dbh, $user, $invoice_id, $amount_text) = @_;
    PIMS::Security::authorize($user, 'billing.pay');
    my $cents = PIMS::Money::parse_cents($amount_text);
    die "Payment must be positive\n" unless $cents > 0;
    return PIMS::DB::transact($dbh, sub {
        my $inv = $dbh->selectrow_hashref(q{SELECT invoice_id, status FROM invoices WHERE invoice_id = ?},
                                          undef, $invoice_id);
        die "Invoice not found\n" unless $inv;
        die "Invoice is already paid\n" if $inv->{status} eq 'PAID';
        my $open = balance($dbh, $invoice_id);
        die "Payment exceeds the open balance of " . PIMS::Money::format_cents($open) . "\n" if $cents > $open;
        $dbh->do(q{INSERT INTO payments (invoice_id, amount_cents, entered_by) VALUES (?,?,?)},
                 undef, $invoice_id, $cents, $user->{user_id});
        if ($cents == $open) {
            $dbh->do(q{UPDATE invoices SET status = 'PAID' WHERE invoice_id = ?}, undef, $invoice_id);
        }
        PIMS::Audit::record($dbh, $user->{user_id}, 'payment.record', 'invoice', $invoice_id);
        return balance($dbh, $invoice_id);
    });
}

1;
