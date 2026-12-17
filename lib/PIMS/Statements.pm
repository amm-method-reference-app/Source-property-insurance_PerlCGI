package PIMS::Statements;
# Customer statements and payment receipts. A statement lists every invoice for the customer's
# policies with the amount paid against it and the balance still due. A receipt confirms one payment.
# Figures are computed from the invoice and payment rows, never stored as separate totals.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Money;
use PIMS::Validate qw(iso_date);
use PIMS::DB;

sub statement {
    my ($dbh, $user, $customer_id, $as_of) = @_;
    PIMS::Security::authorize($user, 'report.read');
    iso_date('As-of date', $as_of);
    my $cust = $dbh->selectrow_hashref(q{SELECT customer_id, last_name, first_name FROM customers WHERE customer_id = ?},
                                       undef, $customer_id);
    die "Customer not found\n" unless $cust;
    my $rows = $dbh->selectall_arrayref(
        q{SELECT i.invoice_id, p.policy_no, i.due_date, i.status, i.amount_cents,
                 COALESCE((SELECT SUM(pm.amount_cents) FROM payments pm WHERE pm.invoice_id = i.invoice_id), 0) AS paid_cents
          FROM invoices i JOIN policies p ON p.policy_id = i.policy_id
          WHERE p.customer_id = ? AND i.due_date <= ?
          ORDER BY i.due_date, i.invoice_id},
        { Slice => {} }, $customer_id, $as_of);
    my ($billed, $paid, $due) = (0, 0, 0);
    for my $r (@$rows) {
        $billed += $r->{amount_cents};
        $paid   += $r->{paid_cents};
        $due    += $r->{amount_cents} - $r->{paid_cents};
    }
    return { customer => $cust, as_of => $as_of, lines => $rows,
             billed_cents => $billed, paid_cents => $paid, due_cents => $due };
}

sub receipt {
    my ($dbh, $user, $payment_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $r = $dbh->selectrow_hashref(
        q{SELECT pm.payment_id, pm.amount_cents, pm.received_at, i.invoice_id, p.policy_no, u.username
          FROM payments pm JOIN invoices i ON i.invoice_id = pm.invoice_id
          JOIN policies p ON p.policy_id = i.policy_id
          LEFT JOIN users u ON u.user_id = pm.entered_by WHERE pm.payment_id = ?}, undef, $payment_id);
    die "Payment not found\n" unless $r;
    $r->{amount_text} = PIMS::Money::format_cents($r->{amount_cents});
    return $r;
}

1;
