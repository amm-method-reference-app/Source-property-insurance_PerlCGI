package PIMS::Accumulation;
# Catastrophe accumulation: total insured value held in each postcode area (the outward part of
# the postcode, for example "AB1" from "AB1 2CD"). An underwriter checks this before binding more
# cover in an area. Figures come from bound policies only; quotes and cancelled policies are ignored.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Money;
use PIMS::Validate qw(postcode_ok);

# Outward code of a postcode: everything before the final inward code (space separated) or,
# when there is no space, the leading letters-and-digits group up to the last three characters.
sub area_of {
    my ($postcode) = @_;
    my $pc = postcode_ok($postcode);
    if ($pc =~ /^([A-Z0-9]{2,4}) [A-Z0-9]{3}$/) {
        return $1;                       # spaced form: "AB1 2CD" -> "AB1"
    }
    die "Postcode '$postcode' is not a full postcode\n" unless $pc =~ /^[A-Z0-9]{5,7}$/;
    return substr($pc, 0, length($pc) - 3);   # unspaced form: "AB12CD" -> "AB1"
}

# Accumulation per area for bound policies, largest first. Each row:
# { area, policies, sum_insured_cents, limit_cents, over_limit }.
sub by_area {
    my ($dbh, $user, $limit_cents) = @_;
    PIMS::Security::authorize($user, 'report.read');
    die "Limit must be a positive whole number of cents\n"
        unless defined $limit_cents && $limit_cents =~ /^\d+$/ && $limit_cents > 0;
    my $rows = $dbh->selectall_arrayref(
        q{SELECT pr.postcode, p.sum_insured_cents FROM policies p
          JOIN properties pr ON pr.property_id = p.property_id WHERE p.status = 'BOUND'},
        { Slice => {} });
    my %area;
    for my $r (@$rows) {
        my $a = eval { area_of($r->{postcode}) } // next;
        $area{$a}{policies}++;
        $area{$a}{sum} += $r->{sum_insured_cents};
    }
    my @out = map {
        { area => $_, policies => $area{$_}{policies}, sum_insured_cents => $area{$_}{sum},
          limit_cents => $limit_cents, over_limit => $area{$_}{sum} > $limit_cents ? 1 : 0 }
    } sort keys %area;
    return [ sort { $b->{sum_insured_cents} <=> $a->{sum_insured_cents} || $a->{area} cmp $b->{area} } @out ];
}

# Would binding a new sum insured in $postcode push its area over the limit? Returns the figures
# so the underwriter can see the headroom, and an 'allowed' flag.
sub headroom {
    my ($dbh, $user, $postcode, $sum_cents, $limit_cents) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    die "Sum insured must be positive\n" unless $sum_cents > 0;
    my $area = area_of($postcode);
    my ($current) = $dbh->selectrow_array(
        q{SELECT COALESCE(SUM(p.sum_insured_cents),0) FROM policies p
          JOIN properties pr ON pr.property_id = p.property_id
          WHERE p.status = 'BOUND' AND UPPER(pr.postcode) LIKE ? || '%'}, undef, $area);
    my $after = $current + $sum_cents;
    return { area => $area, current_cents => $current, after_cents => $after,
             limit_cents => $limit_cents, allowed => $after <= $limit_cents ? 1 : 0 };
}

1;
