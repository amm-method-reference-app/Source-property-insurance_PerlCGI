package PIMS::Worksheet;
# Quote worksheet: shows, step by step, how a premium is reached from the rating factors, so an
# underwriter can check a quote by hand. It uses the same factors and the same arithmetic as
# PIMS::Policy::calculate_premium, and a test confirms the worksheet total equals the quote.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Money;
use PIMS::Policy;
use PIMS::DB;

sub for_property {
    my ($dbh, $user, $property_id, $sum_insured_text, $as_of_year) = @_;
    PIMS::Security::authorize($user, 'report.read');
    die "Property id is required\n" unless ($property_id // '') =~ /^\d+$/;
    my $sum = PIMS::Money::parse_cents($sum_insured_text);
    die "Sum insured must be positive\n" unless $sum > 0;
    my $p = $dbh->selectrow_hashref(q{SELECT property_id, construction, year_built, replacement_value_cents
                                      FROM properties WHERE property_id = ?}, undef, $property_id);
    die "Property not found\n" unless $p;
    die "Sum insured cannot exceed replacement value\n" if $sum > $p->{replacement_value_cents};
    my $year = $as_of_year // ((localtime)[5] + 1900);
    die "Year must be between 1800 and 2100\n" unless $year =~ /^\d+$/ && $year >= 1800 && $year <= 2100;
    my $age = $year - $p->{year_built};
    my $rating = PIMS::Policy::load_rating($dbh);

    my $rate_bp = $rating->{BASE_RATE_BP}{''} // $PIMS::Policy::DEFAULT_RATING{BASE_RATE_BP}{''};
    my $factor = $rating->{CONSTRUCTION_PCT}{ $p->{construction} };
    die "No rating factor for construction $p->{construction}\n" unless defined $factor;
    my $age_factor = 100;
    my $age_band = 'none';
    for my $min (sort { $a <=> $b } keys %{ $rating->{AGE_PCT} }) {
        if ($age >= $min) { $age_factor = $rating->{AGE_PCT}{$min}; $age_band = "from $min years" }
    }
    my $base = PIMS::Money::percent_of($sum, $rate_bp);
    my $after_construction = PIMS::Money::percent_of($base, $factor * 100);
    my $after_age = PIMS::Money::percent_of($after_construction, $age_factor * 100);
    my $premium = $after_age < 1 ? 1 : $after_age;

    my @steps = (
        { step => 'Sum insured', value => PIMS::Money::format_cents($sum) },
        { step => "Base rate ${rate_bp} bp", value => PIMS::Money::format_cents($base) },
        { step => "Construction $p->{construction} at $factor%", value => PIMS::Money::format_cents($after_construction) },
        { step => "Age $age years, band $age_band at $age_factor%", value => PIMS::Money::format_cents($after_age) },
    );
    return { property_id => $property_id, age => $age, steps => \@steps, premium_cents => $premium,
             premium => PIMS::Money::format_cents($premium) };
}

1;
