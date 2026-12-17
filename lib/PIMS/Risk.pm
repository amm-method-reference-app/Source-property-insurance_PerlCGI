package PIMS::Risk;
# Risk scoring for a property. Points come from construction, age, roof age, alarm, flood zone
# and the claims history on the property's policies. The score feeds the referral decision.
use strict;
use warnings;

# Points per factor. Kept as a table so the rules are data, not scattered conditionals.
our %POINTS = (
    construction => { MASONRY => 0, FRAME => 3, STEEL => 1 },
    flood        => { LOW => 0, MEDIUM => 2, HIGH => 5 },
    alarm_none   => 2,
    roof_older_than_30 => 3,
    building_older_than_50 => 2,
    per_prior_claim => 2,
    claim_free_bonus => -1,
);

sub score {
    my (%a) = @_;
    my $score = 0;
    my @reasons;

    my $c = $POINTS{construction}{ $a{construction} // '' };
    die "Unknown construction\n" unless defined $c;
    if ($c) { $score += $c; push @reasons, "construction $a{construction} +$c" }

    my $f = $POINTS{flood}{ $a{flood_zone} // 'LOW' };
    die "Unknown flood zone\n" unless defined $f;
    if ($f) { $score += $f; push @reasons, "flood $a{flood_zone} +$f" }

    if (!$a{alarm}) { $score += $POINTS{alarm_none}; push @reasons, "no alarm +$POINTS{alarm_none}" }

    my $roof_age = $a{as_of_year} - ($a{roof_year} // $a{as_of_year});
    if ($roof_age > 30) { $score += $POINTS{roof_older_than_30}; push @reasons, "roof over 30 years +$POINTS{roof_older_than_30}" }

    my $age = $a{as_of_year} - ($a{year_built} // $a{as_of_year});
    if ($age > 50) { $score += $POINTS{building_older_than_50}; push @reasons, "building over 50 years +$POINTS{building_older_than_50}" }

    my $claims = $a{prior_claims} // 0;
    if ($claims) {
        my $pts = $claims * $POINTS{per_prior_claim};
        $score += $pts; push @reasons, "$claims prior claim(s) +$pts";
    } else {
        $score += $POINTS{claim_free_bonus}; push @reasons, "claim free $POINTS{claim_free_bonus}";
    }

    $score = 0 if $score < 0;
    return { score => $score, reasons => \@reasons };
}

# Band a score into a label used on screens and in referral reasons.
sub band {
    my ($score) = @_;
    return 'LOW'    if $score <= 3;
    return 'MEDIUM' if $score <= 7;
    return 'HIGH';
}

1;
