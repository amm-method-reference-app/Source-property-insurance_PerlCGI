package PIMS::PremiumCheck;
# Premium control. Recomputes the premium for every bound policy from its property and the current
# rating factors, and reports any policy whose stored premium differs. A difference means the premium
# was keyed or imported by hand, or the rating was changed after the policy was bound. The check only
# reports: it never changes a premium, because a difference may be a legitimate endorsement or an
# agreed exception, and that decision belongs to an underwriter.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Money;
use PIMS::Policy;

# Age of a property in whole years at the given calendar year.
sub property_age {
    my ($year_built, $as_of_year) = @_;
    die "Year built is required\n" unless defined $year_built && $year_built =~ /^\d{4}$/;
    my $age = $as_of_year - $year_built;
    return $age < 0 ? 0 : $age;
}

# Breaches: bound policies whose stored premium differs from the recomputed one.
# Each row: { policy_id, policy_no, stored_cents, expected_cents, difference_cents }.
sub mismatches {
    my ($dbh, $user, $as_of_year) = @_;
    PIMS::Security::authorize($user, 'audit.read');
    die "As-of year must be a four-digit year\n" unless defined $as_of_year && $as_of_year =~ /^\d{4}$/;
    my $rating = PIMS::Policy::load_rating($dbh);
    my $rows = $dbh->selectall_arrayref(
        q{SELECT p.policy_id, p.policy_no, p.sum_insured_cents, p.premium_cents,
                 pr.construction, pr.year_built
          FROM policies p JOIN properties pr ON pr.property_id = p.property_id
          WHERE p.status = 'BOUND' ORDER BY p.policy_id}, { Slice => {} });
    my @out;
    for my $r (@$rows) {
        my $expected = PIMS::Policy::calculate_premium(
            sum_insured_cents => $r->{sum_insured_cents},
            construction      => $r->{construction},
            property_age      => property_age($r->{year_built}, $as_of_year),
            rating            => $rating,
        );
        next if $expected == $r->{premium_cents};
        push @out, {
            policy_id => $r->{policy_id}, policy_no => $r->{policy_no},
            stored_cents => $r->{premium_cents}, expected_cents => $expected,
            difference_cents => $r->{premium_cents} - $expected,
        };
    }
    return \@out;
}

# Expected premium for one policy, without comparing (for an underwriter's quick check).
sub expected_for {
    my ($dbh, $user, $policy_id, $as_of_year) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $r = $dbh->selectrow_hashref(
        q{SELECT p.sum_insured_cents, pr.construction, pr.year_built
          FROM policies p JOIN properties pr ON pr.property_id = p.property_id WHERE p.policy_id = ?},
        undef, $policy_id);
    die "Policy not found\n" unless $r;
    return PIMS::Policy::calculate_premium(
        sum_insured_cents => $r->{sum_insured_cents},
        construction      => $r->{construction},
        property_age      => property_age($r->{year_built}, $as_of_year),
        rating            => PIMS::Policy::load_rating($dbh),
    );
}

1;
