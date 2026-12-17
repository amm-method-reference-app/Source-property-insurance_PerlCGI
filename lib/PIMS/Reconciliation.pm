package PIMS::Reconciliation;
# Payment reconciliation. A bank batch is a list of incoming payments keyed by policy number.
# Each line is matched to the oldest open invoice on that policy. A line is:
#   MATCHED           exact amount against the oldest open invoice (payment recorded)
#   AMOUNT_MISMATCH   amount differs from the invoice balance (nothing recorded; needs a person)
#   NO_OPEN_INVOICE   the policy has no open invoice (nothing recorded)
#   UNMATCHED         no such policy (nothing recorded)
# A batch reference may be imported once; re-importing the same reference is refused.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Money;
use PIMS::Billing;
use PIMS::Validate qw(iso_date required_text);
use PIMS::DB;

sub _match_line {
    my ($dbh, $policy_no, $cents) = @_;
    my $p = $dbh->selectrow_hashref(q{SELECT policy_id FROM policies WHERE policy_no = ?}, undef, $policy_no);
    return ('UNMATCHED', undef) unless $p;
    my $inv = $dbh->selectrow_hashref(
        q{SELECT i.invoice_id, i.amount_cents - COALESCE((SELECT SUM(pm.amount_cents) FROM payments pm
              WHERE pm.invoice_id = i.invoice_id), 0) AS balance
          FROM invoices i WHERE i.policy_id = ? AND i.status = 'OPEN'
          ORDER BY i.due_date, i.invoice_id LIMIT 1}, undef, $p->{policy_id});
    return ('NO_OPEN_INVOICE', undef) unless $inv;
    return ('AMOUNT_MISMATCH', $inv->{invoice_id}) unless $inv->{balance} == $cents;
    return ('MATCHED', $inv->{invoice_id});
}

# Imports and matches one batch. $lines is an arrayref of { policy_no, amount, value_date }.
sub import_batch {
    my ($dbh, $user, $batch_ref, $lines) = @_;
    PIMS::Security::authorize($user, 'billing.pay');
    required_text('Batch reference', $batch_ref, 40);
    die "Batch reference may use letters, digits, dash and underscore only\n" unless $batch_ref =~ /^[A-Za-z0-9_-]+$/;
    die "A batch must have at least one line\n" unless ref $lines eq 'ARRAY' && @$lines;
    die "A batch may have at most 500 lines\n" if @$lines > 500;
    my ($seen) = $dbh->selectrow_array(q{SELECT COUNT(*) FROM reconciliation_lines WHERE batch_ref = ?}, undef, $batch_ref);
    die "Batch $batch_ref was already imported\n" if $seen;

    return PIMS::DB::transact($dbh, sub {
        my %count = (MATCHED => 0, AMOUNT_MISMATCH => 0, NO_OPEN_INVOICE => 0, UNMATCHED => 0);
        my $n = 0;
        for my $l (@$lines) {
            $n++;
            my $cents = PIMS::Money::parse_cents($l->{amount});
            die "Line $n: amount must be positive\n" unless $cents > 0;
            iso_date("Line $n value date", $l->{value_date});
            my ($status, $invoice_id) = _match_line($dbh, $l->{policy_no} // '', $cents);
            my $payment_id;
            if ($status eq 'MATCHED') {
                PIMS::Billing::record_payment($dbh, $user, $invoice_id, PIMS::Money::format_cents($cents));
                # record_payment returns the balance, not the id: take the payment it just wrote.
                ($payment_id) = $dbh->selectrow_array(
                    q{SELECT MAX(payment_id) FROM payments WHERE invoice_id = ?}, undef, $invoice_id);
            }
            $dbh->do(q{INSERT INTO reconciliation_lines (batch_ref, line_no, policy_no, amount_cents, value_date,
                       match_status, invoice_id, payment_id) VALUES (?,?,?,?,?,?,?,?)},
                     undef, $batch_ref, $n, $l->{policy_no}, $cents, $l->{value_date}, $status, $invoice_id, $payment_id);
            $count{$status}++;
        }
        PIMS::Audit::record($dbh, $user->{user_id}, 'reconciliation.import', 'batch', $batch_ref);
        return { lines => $n, %count };
    });
}

# Lines in a batch that still need a person (not matched).
sub exceptions {
    my ($dbh, $user, $batch_ref) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(
        q{SELECT line_no, policy_no, amount_cents, value_date, match_status FROM reconciliation_lines
          WHERE batch_ref = ? AND match_status <> 'MATCHED' ORDER BY line_no},
        { Slice => {} }, $batch_ref);
}

1;
