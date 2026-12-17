package PIMS::Payouts;
# Commission payout runs and the operational dashboard. A payout run totals the commissions of
# bound policies per broker for a run date and records one row per broker. A run for a date can
# happen once; running it again for the same date is refused, so payouts are never doubled.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Money;
use PIMS::Validate qw(iso_date);
use PIMS::DB;

sub run_commission_payout {
    my ($dbh, $user, $run_date) = @_;
    PIMS::Security::authorize($user, 'billing.pay');
    iso_date('Run date', $run_date);
    my ($done) = $dbh->selectrow_array(q{SELECT COUNT(*) FROM commission_payouts WHERE run_date = ?}, undef, $run_date);
    die "A commission payout already ran for $run_date\n" if $done;
    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->selectall_arrayref(
            q{SELECT c.broker, COUNT(*), SUM(c.amount_cents) FROM commissions c
              JOIN policies p ON p.policy_id = c.policy_id WHERE p.status = 'BOUND'
              GROUP BY c.broker ORDER BY c.broker});
        for my $r (@$rows) {
            $dbh->do(q{INSERT INTO commission_payouts (run_date, broker, policy_count, total_cents) VALUES (?,?,?,?)},
                     undef, $run_date, $r->[0], $r->[1], $r->[2]);
        }
        PIMS::Audit::record($dbh, $user->{user_id}, 'payout.run', 'payout', $run_date);
        my $total = 0;
        $total += $_->[2] for @$rows;
        return { brokers => scalar @$rows, total_cents => $total };
    });
}

# Batch entry point: same rules as the screen, but no interactive user. The job runs as the system,
# so it records its audit rows with no user id.
sub run_job_payout {
    my ($dbh, $run_date) = @_;
    iso_date('Run date', $run_date);
    my ($done) = $dbh->selectrow_array(q{SELECT COUNT(*) FROM commission_payouts WHERE run_date = ?}, undef, $run_date);
    die "A commission payout already ran for $run_date\n" if $done;
    my $rows = $dbh->selectall_arrayref(
        q{SELECT c.broker, COUNT(*), SUM(c.amount_cents) FROM commissions c
          JOIN policies p ON p.policy_id = c.policy_id WHERE p.status = 'BOUND'
          GROUP BY c.broker ORDER BY c.broker});
    for my $r (@$rows) {
        $dbh->do(q{INSERT INTO commission_payouts (run_date, broker, policy_count, total_cents) VALUES (?,?,?,?)},
                 undef, $run_date, $r->[0], $r->[1], $r->[2]);
    }
    PIMS::Audit::record($dbh, undef, 'job.commission_payout', 'payout', $run_date);
    my $total = 0;
    $total += $_->[2] for @$rows;
    return { brokers => scalar @$rows, total_cents => $total };
}

sub payouts_for {
    my ($dbh, $user, $run_date) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(
        q{SELECT broker, policy_count, total_cents FROM commission_payouts WHERE run_date = ? ORDER BY broker},
        { Slice => {} }, $run_date);
}

# Dashboard figures, each from a single query so the numbers can be traced to the data.
sub dashboard {
    my ($dbh, $user, $as_of) = @_;
    PIMS::Security::authorize($user, 'report.read');
    iso_date('As-of date', $as_of);
    my %d;
    ($d{bound_policies})   = $dbh->selectrow_array(q{SELECT COUNT(*) FROM policies WHERE status = 'BOUND'});
    ($d{referred})         = $dbh->selectrow_array(q{SELECT COUNT(*) FROM policies WHERE status = 'REFERRED'});
    ($d{lapsed})           = $dbh->selectrow_array(q{SELECT COUNT(*) FROM policies WHERE status = 'LAPSED'});
    ($d{open_claims})      = $dbh->selectrow_array(q{SELECT COUNT(*) FROM claims WHERE status = 'OPEN'});
    ($d{fraud_holds})      = $dbh->selectrow_array(q{SELECT COUNT(*) FROM fraud_reviews WHERE status = 'OPEN'});
    ($d{open_reserves_cents}) = $dbh->selectrow_array(q{SELECT COALESCE(SUM(reserve_cents - paid_cents),0) FROM claims WHERE status = 'OPEN'});
    ($d{overdue_invoices}) = $dbh->selectrow_array(
        q{SELECT COUNT(*) FROM invoices WHERE status = 'OPEN' AND due_date < ?}, undef, $as_of);
    ($d{open_refunds})     = $dbh->selectrow_array(q{SELECT COUNT(*) FROM refunds WHERE status = 'PENDING'});
    ($d{unread_notices})   = $dbh->selectrow_array(q{SELECT COUNT(*) FROM notifications WHERE read_flag = 0});
    return \%d;
}

1;
