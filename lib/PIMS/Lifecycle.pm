package PIMS::Lifecycle;
# Policy lifecycle: endorsement, renewal, pro-rata cancellation with refund, and refund approval.
# Money is integer cents throughout. Refunds above the approval threshold need an ADMIN.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Money;
use PIMS::Policy;
use PIMS::DB;

sub _date_ok { $_[0] && $_[0] =~ /^\d{4}-\d{2}-\d{2}$/ }

# Pro-rata share of a premium remaining after $cancel_date, in whole days, rounded half-up.
# Dates are YYYY-MM-DD strings; day counts use the Julian day number so no time zone is involved.
sub days_between {
    my ($from, $to) = @_;
    my ($y1, $m1, $d1) = split /-/, $from;
    my ($y2, $m2, $d2) = split /-/, $to;
    return _jdn($y2, $m2, $d2) - _jdn($y1, $m1, $d1);
}

sub _jdn {
    my ($y, $m, $d) = @_;
    my $a = int((14 - $m) / 12);
    my $yy = $y + 4800 - $a;
    my $mm = $m + 12 * $a - 3;
    return $d + int((153 * $mm + 2) / 5) + 365 * $yy + int($yy / 4) - int($yy / 100) + int($yy / 400) - 32045;
}

sub unearned_cents {
    my (%a) = @_;
    my $total_days = days_between($a{start_date}, $a{end_date});
    my $left = days_between($a{cancel_date}, $a{end_date});
    die "Cancellation date is outside the policy period\n" if $left < 0 || $left > $total_days;
    return 0 if $total_days <= 0;
    my $num = $a{premium_cents} * $left;
    return $num >= 0 ? int(($num + int($total_days / 2)) / $total_days) : 0;
}

sub endorse {
    my ($dbh, $user, $policy_id, %a) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    my $p = $dbh->selectrow_hashref(q{SELECT * FROM policies WHERE policy_id = ?}, undef, $policy_id);
    die "Policy not found\n" unless $p;
    die "Only BOUND policies can be endorsed (status is $p->{status})\n" unless $p->{status} eq 'BOUND';
    my $new_sum = PIMS::Money::parse_cents($a{sum_insured} // PIMS::Money::format_cents($p->{sum_insured_cents}));
    die "Sum insured must be positive\n" unless $new_sum > 0;
    my $prop = $dbh->selectrow_hashref(q{SELECT construction, year_built, replacement_value_cents FROM properties WHERE property_id = (SELECT property_id FROM policies WHERE policy_id = ?)},
                                       undef, $policy_id);
    die "Endorsed sum insured cannot exceed replacement value\n" if $new_sum > $prop->{replacement_value_cents};
    my $age = (localtime)[5] + 1900 - $prop->{year_built};
    my $new_premium = PIMS::Policy::calculate_premium(sum_insured_cents => $new_sum,
        construction => $prop->{construction}, property_age => $age);
    my $delta = $new_premium - $p->{premium_cents};

    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{UPDATE policies SET sum_insured_cents = ?, premium_cents = ? WHERE policy_id = ? AND status = 'BOUND'},
                 undef, $new_sum, $new_premium, $policy_id);
        $dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date) VALUES (?,?,?)}, undef, $policy_id,
                 $delta > 0 ? $delta : 1, $a{due_date} // $p->{end_date}) if $delta > 0;
        PIMS::Audit::record($dbh, $user->{user_id}, 'policy.endorse', 'policy', $policy_id);
        return { premium_cents => $new_premium, additional_cents => $delta > 0 ? $delta : 0 };
    });
}

sub renew {
    my ($dbh, $user, $policy_id, $new_start) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    die "New start date must be YYYY-MM-DD\n" unless _date_ok($new_start);
    my $p = $dbh->selectrow_hashref(q{SELECT * FROM policies WHERE policy_id = ?}, undef, $policy_id);
    die "Policy not found\n" unless $p;
    die "Only BOUND policies can be renewed (status is $p->{status})\n" unless $p->{status} eq 'BOUND';
    die "Renewal must start on or after the current end date\n" if $new_start lt $p->{end_date};
    my ($existing) = $dbh->selectrow_array(q{SELECT policy_id FROM policies WHERE renewed_from = ?}, undef, $policy_id);
    die "Policy has already been renewed (policy $existing)\n" if $existing;
    my ($y, $m, $d) = split /-/, $new_start;
    my $new_end = sprintf('%04d-%02d-%02d', $y + 1, $m, $d);

    return PIMS::DB::transact($dbh, sub {
        my ($n) = $dbh->selectrow_array(q{SELECT COALESCE(MAX(policy_id), 0) + 1 FROM policies});
        my $no = sprintf('POL-%06d', $n);
        $dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
                   deductible_cents, start_date, end_date, renewed_from) VALUES (?,?,?, 'QUOTED', ?,?,?,?,?,?)},
                 undef, $no, $p->{customer_id}, $p->{property_id}, $p->{sum_insured_cents},
                 $p->{premium_cents}, $p->{deductible_cents}, $new_start, $new_end, $policy_id);
        my $new_id = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
        $dbh->do(q{UPDATE policies SET status = 'EXPIRED' WHERE policy_id = ? AND status = 'BOUND'}, undef, $policy_id);
        PIMS::Audit::record($dbh, $user->{user_id}, 'policy.renew', 'policy', $policy_id);
        return { new_policy_id => $new_id, policy_no => $no, status => 'QUOTED' };
    });
}

sub cancel_pro_rata {
    my ($dbh, $user, $policy_id, $cancel_date, $cfg) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    die "Cancellation date must be YYYY-MM-DD\n" unless _date_ok($cancel_date);
    my $p = $dbh->selectrow_hashref(q{SELECT * FROM policies WHERE policy_id = ?}, undef, $policy_id);
    die "Policy not found\n" unless $p;
    die "Only BOUND policies can be cancelled (status is $p->{status})\n" unless $p->{status} eq 'BOUND';
    my $refund = unearned_cents(premium_cents => $p->{premium_cents}, start_date => $p->{start_date},
                                end_date => $p->{end_date}, cancel_date => $cancel_date);
    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->do(q{UPDATE policies SET status = 'CANCELLED' WHERE policy_id = ? AND status = 'BOUND'},
                            undef, $policy_id);
        die "Policy changed concurrently; reload and retry\n" unless $rows == 1;
        my $rid;
        if ($refund > 0) {
            $dbh->do(q{INSERT INTO refunds (policy_id, amount_cents, reason, requested_by) VALUES (?,?,?,?)},
                     undef, $policy_id, $refund, "Pro-rata cancellation on $cancel_date", $user->{user_id});
            $rid = $dbh->last_insert_id(undef, undef, 'refunds', 'refund_id');
        }
        PIMS::Audit::record($dbh, $user->{user_id}, 'policy.cancel_pro_rata', 'policy', $policy_id);
        return { refund_cents => $refund, refund_id => $rid };
    });
}

sub approve_refund {
    my ($dbh, $user, $refund_id, $cfg) = @_;
    PIMS::Security::authorize($user, 'billing.pay');
    my $r = $dbh->selectrow_hashref(q{SELECT refund_id, amount_cents, status, requested_by FROM refunds WHERE refund_id = ?},
                                    undef, $refund_id);
    die "Refund not found\n" unless $r;
    die "Refund is already approved\n" if $r->{status} eq 'APPROVED';
    die "A different person must approve this refund\n" if $r->{requested_by} == $user->{user_id};
    my $limit = $cfg->get('payment_approval_cents');
    die "Refunds over " . PIMS::Money::format_cents($limit) . " need an ADMIN approver\n"
        if $r->{amount_cents} > $limit && $user->{role} ne 'ADMIN';
    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->do(q{UPDATE refunds SET status = 'APPROVED', approved_by = ? WHERE refund_id = ? AND status = 'PENDING'},
                            undef, $user->{user_id}, $refund_id);
        die "Refund was approved concurrently\n" unless $rows == 1;
        PIMS::Audit::record($dbh, $user->{user_id}, 'refund.approve', 'refund', $refund_id);
        return 'APPROVED';
    });
}

1;
