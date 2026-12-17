package PIMS::NoClaims;
# No-claims discount. A customer earns one step of discount for each completed claim-free year on
# the same property, up to a cap. Any claim on the property in the current year resets the count.
# The discount is a percentage of the base premium in basis points. The count is derived from the
# claims table, so it can be recomputed at any time and always matches the claims history.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Money;
use PIMS::Validate qw(iso_date bounded_int);

our $STEP_BP = 1000;   # each claim-free year adds 10%
our $CAP_BP  = 3000;   # never more than 30%

# Whole claim-free years between the last claim on the property (or the first policy start, when
# there has never been a claim) and the as-of date. Counts complete years only.
sub claim_free_years {
    my ($dbh, $user, $property_id, $as_of) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $date = iso_date('As-of date', $as_of);
    my ($last_claim) = $dbh->selectrow_array(
        q{SELECT MAX(c.loss_date) FROM claims c JOIN policies p ON p.policy_id = c.policy_id
          WHERE p.property_id = ? AND c.loss_date <= ?}, undef, $property_id, $date);
    my ($first_start) = $dbh->selectrow_array(
        q{SELECT MIN(start_date) FROM policies WHERE property_id = ? AND status IN ('BOUND','EXPIRED','CANCELLED')},
        undef, $property_id);
    return 0 unless defined $first_start;
    my $from = defined $last_claim ? $last_claim : $first_start;
    return _whole_years($from, $date);
}

# Complete years between two ISO dates, counting anniversaries reached on or before $to.
sub _whole_years {
    my ($from, $to) = @_;
    my ($fy, $fm, $fd) = $from =~ /^(\d{4})-(\d{2})-(\d{2})$/;
    my ($ty, $tm, $td) = $to   =~ /^(\d{4})-(\d{2})-(\d{2})$/;
    my $years = $ty - $fy;
    $years-- if ($tm < $fm) || ($tm == $fm && $td < $fd);
    return $years < 0 ? 0 : $years;
}

# Discount in basis points for a number of claim-free years.
sub discount_bp {
    my ($years) = @_;
    die "Years must be a whole number\n" unless defined $years && $years =~ /^\d+$/;
    my $bp = $years * $STEP_BP;
    return $bp > $CAP_BP ? $CAP_BP : $bp;
}

# Premium after the no-claims discount, rounded half-up to whole cents.
sub discounted_premium {
    my ($base_cents, $years) = @_;
    die "Base premium must be a whole number of cents\n" unless defined $base_cents && $base_cents =~ /^\d+$/;
    my $off = PIMS::Money::percent_of($base_cents, discount_bp($years));
    return { base_cents => $base_cents, discount_cents => $off,
             premium_cents => $base_cents - $off, years => $years,
             discount_bp => discount_bp($years) };
}

# Summary for a policy: its property's claim-free years and the resulting discounted premium.
sub for_policy {
    my ($dbh, $user, $policy_id, $as_of) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my ($prop, $premium) = $dbh->selectrow_array(
        q{SELECT property_id, premium_cents FROM policies WHERE policy_id = ?}, undef, $policy_id);
    die "Policy not found\n" unless defined $prop;
    my $years = claim_free_years($dbh, $user, $prop, $as_of);
    return discounted_premium($premium, $years);
}

1;
