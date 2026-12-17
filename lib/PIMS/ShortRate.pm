package PIMS::ShortRate;
# Short-rate cancellation. When the customer cancels early, the insurer keeps a larger share of the
# premium than the time used would justify, as a penalty for early cancellation. The share retained
# is looked up from a table by the proportion of the policy term already elapsed. Compare
# PIMS::Lifecycle::cancel_pro_rata, which refunds exactly the unused time. This module is used only
# when the policy terms say short-rate applies (a flag, passed in by the caller).
use strict;
use warnings;
use PIMS::Calendar;
use PIMS::Money;

# Retained share of the premium, by proportion of term elapsed (inclusive upper bound, in basis
# points of the term). The last band covers the rest of the term.
our @RETAINED = (
    [ 1000, 3000 ],   # up to 10% elapsed: 30% retained
    [ 2500, 4000 ],   # up to 25% elapsed: 40% retained
    [ 5000, 6000 ],   # up to 50% elapsed: 60% retained
    [ 7500, 8000 ],   # up to 75% elapsed: 80% retained
    [ 10000, 10000 ], # beyond 75% elapsed: the full premium is retained
);

# Basis points of the term elapsed at the cancellation date, rounded down, capped at 10000.
sub elapsed_bp {
    my ($start, $end, $cancel) = @_;
    my $term = PIMS::Calendar::jdn(split /-/, $end) - PIMS::Calendar::jdn(split /-/, $start);
    die "Policy term must be positive\n" unless $term > 0;
    my $used = PIMS::Calendar::jdn(split /-/, $cancel) - PIMS::Calendar::jdn(split /-/, $start);
    return 0 if $used <= 0;
    my $bp = int($used * 10000 / $term);
    return $bp > 10000 ? 10000 : $bp;
}

# Retained basis points for a given elapsed proportion, from the table.
sub retained_bp {
    my ($elapsed) = @_;
    die "Elapsed must be between 0 and 10000 basis points\n"
        unless defined $elapsed && $elapsed =~ /^\d+$/ && $elapsed <= 10000;
    for my $band (@RETAINED) {
        return $band->[1] if $elapsed <= $band->[0];
    }
    return 10000;
}

# Refund for a short-rate cancellation: premium less the retained share, whole cents, never below 0.
sub refund {
    my ($premium_cents, $start, $end, $cancel) = @_;
    die "Premium must be a whole number of cents\n"
        unless defined $premium_cents && $premium_cents =~ /^\d+$/;
    my $elapsed = elapsed_bp($start, $end, $cancel);
    my $retained_bp = retained_bp($elapsed);
    my $retained = PIMS::Money::percent_of($premium_cents, $retained_bp);
    my $refund = $premium_cents - $retained;
    $refund = 0 if $refund < 0;
    return { premium_cents => $premium_cents, elapsed_bp => $elapsed, retained_bp => $retained_bp,
             retained_cents => $retained, refund_cents => $refund };
}

1;
