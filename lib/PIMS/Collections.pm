package PIMS::Collections;
# Collections: payment reminders, arrears letters and lapsing of policies for non-payment.
# A policy with an invoice open past a grace period lapses. Lapsing is a status transition, so it
# is recorded in policy history and the audit log, and can be reversed by a payment in full.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::History;
use PIMS::Money;
use PIMS::Validate qw(iso_date bounded_int);
use PIMS::DB;

# Days a payment may run late before a policy lapses. Stored in config, passed in here.
sub arrears_report {
    my ($dbh, $user, $as_of) = @_;
    PIMS::Security::authorize($user, 'billing.write');
    iso_date('As-of date', $as_of);
    return $dbh->selectall_arrayref(
        q{SELECT p.policy_id, p.policy_no, COUNT(i.invoice_id) AS open_invoices,
                 SUM(i.amount_cents) AS open_cents, MIN(i.due_date) AS oldest_due,
                 CAST(julianday(?) - julianday(MIN(i.due_date)) AS INTEGER) AS days_late
          FROM invoices i JOIN policies p ON p.policy_id = i.policy_id
          WHERE i.status = 'OPEN' AND i.due_date < ? AND p.status = 'BOUND'
          GROUP BY p.policy_id ORDER BY days_late DESC, p.policy_id},
        { Slice => {} }, $as_of, $as_of);
}

# Lapses bound policies whose oldest open invoice is older than $grace_days at $as_of.
sub lapse_for_nonpayment {
    my ($dbh, $as_of, $grace_days) = @_;
    bounded_int('Grace days', $grace_days, 0, 365);
    iso_date('As-of date', $as_of);
    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->selectall_arrayref(
            q{SELECT p.policy_id, p.status FROM policies p
              WHERE p.status = 'BOUND' AND EXISTS (
                SELECT 1 FROM invoices i WHERE i.policy_id = p.policy_id AND i.status = 'OPEN'
                AND julianday(?) - julianday(i.due_date) > CAST(? AS INTEGER))
              ORDER BY p.policy_id}, undef, $as_of, $grace_days + 0);
        for my $r (@$rows) {
            $dbh->do(q{UPDATE policies SET status = 'LAPSED' WHERE policy_id = ? AND status = 'BOUND'}, undef, $r->[0]);
            PIMS::History::record_status($dbh, undef, $r->[0], 'BOUND', 'LAPSED', 'job.lapse');
            PIMS::Audit::record($dbh, undef, 'job.lapse', 'policy', $r->[0]);
        }
        return { lapsed => scalar @$rows };
    });
}

# Reinstates a lapsed policy once every open invoice on it has been paid.
sub reinstate_if_paid {
    my ($dbh, $user, $policy_id) = @_;
    PIMS::Security::authorize($user, 'billing.pay');
    my $p = $dbh->selectrow_hashref(q{SELECT policy_id, status FROM policies WHERE policy_id = ?}, undef, $policy_id);
    die "Policy not found\n" unless $p;
    die "Only a LAPSED policy can be reinstated this way\n" unless $p->{status} eq 'LAPSED';
    my ($open) = $dbh->selectrow_array(q{SELECT COUNT(*) FROM invoices WHERE policy_id = ? AND status = 'OPEN'},
                                       undef, $policy_id);
    die "Reinstatement needs all open invoices paid ($open still open)\n" if $open;
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{UPDATE policies SET status = 'BOUND' WHERE policy_id = ? AND status = 'LAPSED'}, undef, $policy_id);
        PIMS::History::record_status($dbh, $user->{user_id}, $policy_id, 'LAPSED', 'BOUND', 'policy.reinstate_lapsed');
        PIMS::Audit::record($dbh, $user->{user_id}, 'policy.reinstate_lapsed', 'policy', $policy_id);
        return 'BOUND';
    });
}

1;
