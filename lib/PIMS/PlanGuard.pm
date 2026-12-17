package PIMS::PlanGuard;
# Guard for new instalment plans. A plan spreads a balance over future invoices, so it must not be
# granted on a policy that is already behind on payment: a customer who is more than a set number of
# days overdue needs a collections decision first. The threshold is configuration (plan_max_days_late),
# passed in by the caller. Use check() before creating any plan.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Validate qw(iso_date bounded_int);
use PIMS::Calendar;

our $DEFAULT_MAX_DAYS_LATE = 30;

# Returns { allowed => 1|0, days_late => n, open_invoices => n, reason => text }.
# days_late is the oldest open overdue invoice on the policy, as of the date given.
sub check {
    my ($dbh, $user, $policy_id, $as_of, $max_days) = @_;
    PIMS::Security::authorize($user, 'billing.write');
    my $date = iso_date('As-of date', $as_of);
    my $limit = bounded_int('Maximum days late', $max_days // $DEFAULT_MAX_DAYS_LATE, 0, 3650);
    my ($oldest, $open) = $dbh->selectrow_array(
        q{SELECT MIN(due_date), COUNT(*) FROM invoices WHERE policy_id = ? AND status = 'OPEN' AND due_date < ?},
        undef, $policy_id, $date);
    $open //= 0;
    my $days = 0;
    if (defined $oldest) {
        $days = PIMS::Calendar::jdn(split /-/, $date) - PIMS::Calendar::jdn(split /-/, $oldest);
    }
    my $allowed = $days > $limit ? 0 : 1;
    my $reason = $allowed
        ? ($open ? "$open overdue invoice(s), oldest $days day(s) late, within the limit of $limit"
                 : 'no overdue invoices')
        : "oldest overdue invoice is $days day(s) late, over the limit of $limit; a collections decision is needed";
    return { allowed => $allowed, days_late => $days, open_invoices => $open, reason => $reason };
}

# Convenience: dies with the reason when a plan is not allowed.
sub require_allowed {
    my ($dbh, $user, $policy_id, $as_of, $max_days) = @_;
    my $r = check($dbh, $user, $policy_id, $as_of, $max_days);
    die $r->{reason} . "\n" unless $r->{allowed};
    return $r;
}

1;
