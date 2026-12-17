package PIMS::Integrity;
# Data integrity checks. Each check is a query that should return no rows when the data is sound.
# The checks cover invariants the business code depends on: money that does not add up, status
# values that contradict their children, and references that point nowhere. Run by the ADMIN
# from the Integrity screen or by bin/integrity.pl. A check never repairs data; it only reports.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;

my @CHECKS = (
    [ 'claims_paid_over_reserve',
      q{SELECT claim_id FROM claims WHERE paid_cents > reserve_cents AND status = 'OPEN'} ],
    [ 'claim_paid_differs_from_payments',
      q{SELECT c.claim_id FROM claims c WHERE c.paid_cents <>
          (SELECT COALESCE(SUM(cp.amount_cents), 0) FROM claim_payments cp WHERE cp.claim_id = c.claim_id)} ],
    [ 'invoice_paid_but_balance_open',
      q{SELECT i.invoice_id FROM invoices i WHERE i.status = 'PAID' AND i.amount_cents >
          (SELECT COALESCE(SUM(p.amount_cents), 0) FROM payments p WHERE p.invoice_id = i.invoice_id)} ],
    [ 'invoice_open_but_fully_paid',
      q{SELECT i.invoice_id FROM invoices i WHERE i.status = 'OPEN' AND i.amount_cents <=
          (SELECT COALESCE(SUM(p.amount_cents), 0) FROM payments p WHERE p.invoice_id = i.invoice_id)} ],
    [ 'overpaid_invoice',
      q{SELECT i.invoice_id FROM invoices i WHERE i.amount_cents <
          (SELECT COALESCE(SUM(p.amount_cents), 0) FROM payments p WHERE p.invoice_id = i.invoice_id)} ],
    [ 'fraud_flag_without_open_review',
      q{SELECT c.claim_id FROM claims c WHERE c.fraud_flag = 1 AND NOT EXISTS
          (SELECT 1 FROM fraud_reviews f WHERE f.claim_id = c.claim_id AND f.status = 'OPEN')
          AND c.status = 'OPEN'} ],
    [ 'open_review_on_closed_claim',
      q{SELECT f.review_id FROM fraud_reviews f JOIN claims c ON c.claim_id = f.claim_id
          WHERE f.status = 'OPEN' AND c.status = 'CLOSED'} ],
    [ 'renewed_policy_still_bound_predecessor',
      q{SELECT p.policy_id FROM policies p JOIN policies n ON n.renewed_from = p.policy_id
          WHERE p.status = 'BOUND'} ],
    [ 'commission_on_missing_policy',
      q{SELECT c.commission_id FROM commissions c WHERE c.policy_id NOT IN (SELECT policy_id FROM policies)} ],
    [ 'reconciliation_payment_missing',
      q{SELECT l.line_id FROM reconciliation_lines l WHERE l.match_status = 'MATCHED' AND l.payment_id IS NULL} ],
    [ 'complaint_due_before_receipt',
      q{SELECT complaint_id FROM complaints WHERE due_on < received_on} ],
);

sub check_names {
    return map { $_->[0] } @CHECKS;
}

# Runs every check. Returns { ok => 0|1, problems => [ { check, count, sample_ids } ] }.
sub run_all {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'audit.read');
    my @problems;
    for my $c (@CHECKS) {
        my ($name, $sql) = @$c;
        my $rows = $dbh->selectall_arrayref($sql);
        next unless @$rows;
        my @ids = map { $_->[0] } @$rows;
        my $max = @ids > 10 ? 10 : scalar @ids;
        push @problems, { check => $name, count => scalar @ids, sample_ids => [ @ids[0 .. $max - 1] ] };
    }
    # The audit outcome column allows only OK or FAILED; a run with problems is recorded as FAILED.
    PIMS::Audit::record($dbh, $user->{user_id}, 'integrity.run', 'database', undef, @problems ? 'FAILED' : 'OK');
    return { ok => (@problems ? 0 : 1), checks => scalar @CHECKS, problems => \@problems };
}

1;
