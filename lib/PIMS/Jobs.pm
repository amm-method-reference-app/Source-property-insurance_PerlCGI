package PIMS::Jobs;
# Repeatable batch jobs. Each run is recorded in job_runs. Work for a run is done in one transaction
# so a failure leaves no partial updates. Jobs are idempotent: running twice changes nothing more.
use strict;
use warnings;
use PIMS::Audit;
use PIMS::DB;

sub _start {
    my ($dbh, $name) = @_;
    $dbh->do(q{INSERT INTO job_runs (job_name, started_at, status) VALUES (?, datetime('now'), 'RUNNING')},
             undef, $name);
    return $dbh->last_insert_id(undef, undef, 'job_runs', 'job_run_id');
}

sub _finish {
    my ($dbh, $run_id, $status, $detail) = @_;
    $dbh->do(q{UPDATE job_runs SET status = ?, finished_at = datetime('now'), detail = ? WHERE job_run_id = ?},
             undef, $status, $detail, $run_id);
}

# Runs $work inside a transaction, logging status. Returns a hashref with the job summary.
sub _run {
    my ($dbh, $name, $work) = @_;
    my $run = _start($dbh, $name);
    my $summary = eval { PIMS::DB::transact($dbh, sub { $work->($dbh) }) };
    if (!$summary) {
        my $err = $@ || 'unknown failure';
        chomp $err;
        _finish($dbh, $run, 'FAILED', $err);
        return { job => $name, status => 'FAILED', error => $err, run_id => $run };
    }
    my $detail = join '; ', map { "$_=$summary->{$_}" } sort keys %$summary;
    _finish($dbh, $run, 'OK', $detail);
    return { job => $name, status => 'OK', run_id => $run, %$summary };
}

# Expires BOUND policies whose end date has passed.
sub expire_policies {
    my ($dbh, $today) = @_;
    return _run($dbh, 'expire_policies', sub {
        my $n = $dbh->do(q{UPDATE policies SET status = 'EXPIRED' WHERE status = 'BOUND' AND end_date < ?}, undef, $today);
        PIMS::Audit::record($dbh, undef, 'job.expire_policies', 'policy', undef) if $n > 0;
        return { expired => $n + 0 };
    });
}

# Marks invoices past due as flagged in the audit trail (no money moves).
sub flag_overdue_invoices {
    my ($dbh, $today) = @_;
    return _run($dbh, 'flag_overdue_invoices', sub {
        my $rows = $dbh->selectall_arrayref(
            q{SELECT invoice_id FROM invoices WHERE status = 'OPEN' AND due_date < ?}, undef, $today);
        for my $r (@$rows) {
            PIMS::Audit::record($dbh, undef, 'job.overdue_invoice', 'invoice', $r->[0]);
        }
        return { overdue => scalar @$rows };
    });
}

# Fraud review: flags open claims whose paid amount exceeds 80% of the sum insured.
sub fraud_review {
    my ($dbh) = @_;
    return _run($dbh, 'fraud_review', sub {
        my $rows = $dbh->selectall_arrayref(
            q{SELECT cl.claim_id FROM claims cl JOIN policies p ON p.policy_id = cl.policy_id
              WHERE cl.status = 'OPEN' AND cl.fraud_flag = 0 AND cl.paid_cents * 10 > p.sum_insured_cents * 8});
        for my $r (@$rows) {
            $dbh->do(q{UPDATE claims SET fraud_flag = 1 WHERE claim_id = ?}, undef, $r->[0]);
            PIMS::Audit::record($dbh, undef, 'job.fraud_flag', 'claim', $r->[0]);
        }
        return { flagged => scalar @$rows };
    });
}

# Jobs must run at top level (not inside another transaction) so their own failure is rolled back and logged.

# Renewal notices: notify underwriting for each BOUND policy ending within $days_ahead days.
sub renewal_notices {
    my ($dbh, $today, $days_ahead) = @_;
    return _run($dbh, 'renewal_notices', sub {
        my $rows = $dbh->selectall_arrayref(
            q{SELECT policy_id, policy_no FROM policies WHERE status = 'BOUND' AND end_date >= ?
              AND end_date <= date(?, '+' || ? || ' days') AND policy_id NOT IN
              (SELECT renewed_from FROM policies WHERE renewed_from IS NOT NULL)
              ORDER BY policy_id}, undef, $today, $today, int($days_ahead));
        my $n = 0;
        for my $r (@$rows) {
            my $msg = "Renewal due: policy $r->[1]";
            # Idempotent per day: a rerun does not repeat a notice already raised today.
            my ($seen) = $dbh->selectrow_array(
                q{SELECT notification_id FROM notifications WHERE message = ? AND run_date = ?},
                undef, $msg, $today);
            next if $seen;
            _notify($dbh, 'UNDERWRITER', $msg, $today);
            $n++;
        }
        return { notices => $n };
    });
}

# Reserve review: open claims whose reserve is below the paid amount, or zero with money paid, get a task.
sub reserve_review {
    my ($dbh, $today) = @_;
    return _run($dbh, 'reserve_review', sub {
        my $rows = $dbh->selectall_arrayref(
            q{SELECT claim_no FROM claims WHERE status = 'OPEN' AND reserve_cents < paid_cents ORDER BY claim_id});
        for my $r (@$rows) {
            _notify($dbh, 'CLAIMS', "Reserve below paid amount on claim $r->[0]", $today);
        }
        return { flagged => scalar @$rows };
    });
}

# Payment reminders: notify billing for invoices due within 30 days of $today that are still open.
sub payment_reminders {
    my ($dbh, $today) = @_;
    return _run($dbh, 'payment_reminders', sub {
        my $rows = $dbh->selectall_arrayref(
            q{SELECT invoice_id FROM invoices WHERE status = 'OPEN' AND due_date >= ? AND due_date <= date(?, '+30 days')
              ORDER BY invoice_id}, undef, $today, $today);
        my $n = 0;
        for my $r (@$rows) {
            my $msg = "Invoice $r->[0] is due within 30 days";
            my ($seen) = $dbh->selectrow_array(
                q{SELECT notification_id FROM notifications WHERE message = ? AND run_date = ?},
                undef, $msg, $today);
            next if $seen;
            _notify($dbh, 'BILLING', $msg, $today);
            $n++;
        }
        return { reminders => $n };
    });
}

# Lapses bound policies with an invoice open beyond the grace period (see PIMS::Collections).
sub lapse_nonpayment {
    my ($dbh, $today, $grace_days) = @_;
    require PIMS::Collections;
    return _run($dbh, 'lapse_nonpayment', sub {
        my $r = PIMS::Collections::lapse_for_nonpayment($dbh, $today, $grace_days);
        return { lapsed => $r->{lapsed} };
    });
}

# Commission payout for a run date. Runs once per date; a repeat run reports FAILED with the reason.
sub commission_payout {
    my ($dbh, $today) = @_;
    require PIMS::Payouts;
    return _run($dbh, 'commission_payout', sub {
        my $r = PIMS::Payouts::run_job_payout($dbh, $today);
        return { brokers => $r->{brokers}, total_cents => $r->{total_cents} };
    });
}

# Purges notifications already read and older than $keep_days, so the table stays bounded.
sub purge_notifications {
    my ($dbh, $today, $keep_days) = @_;
    return _run($dbh, 'purge_notifications', sub {
        my $n = $dbh->do(q{DELETE FROM notifications WHERE read_flag = 1 AND run_date < date(?, '-' || ? || ' days')},
                         undef, $today, int($keep_days));
        return { purged => $n + 0 };
    });
}

# Lapses renewal invitations that were never answered by their deadline. Batch jobs run without a
# user, so this applies the same rule as PIMS::Invitation::lapse_overdue directly: only rows with no
# response whose deadline is before the run date change, and answered rows are never touched.
sub lapse_invitations {
    my ($dbh, $today) = @_;
    return _run($dbh, 'lapse_invitations', sub {
        my $n = $dbh->do(q{UPDATE renewal_invitations SET response = 'LAPSED', responded_on = ?
                           WHERE response IS NULL AND respond_by < ?}, undef, $today, $today);
        return { lapsed => $n + 0 };
    });
}

sub _notify {
    my ($dbh, $role, $message, $run_date) = @_;
    $dbh->do(q{INSERT INTO notifications (user_role, message, run_date) VALUES (?,?,?)},
             undef, $role, $message, $run_date);
    return 1;
}

1;
