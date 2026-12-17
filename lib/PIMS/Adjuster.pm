package PIMS::Adjuster;
# Loss adjustment. Turns an assessed loss into the amount payable under the policy, in this order:
#   1. Average clause: if the sum insured is below the replacement value, the claim is scaled by
#      sum insured / replacement value (underinsurance), rounded half-up to whole cents.
#   2. Cap: the payable never exceeds the sum insured.
#   3. Deductible: the deductible is taken off the result, and the payable never goes below zero.
# Every step is returned so the adjustment can be shown to the customer line by line.
use strict;
use warnings;
use PIMS::Security;

sub _whole {
    my ($label, $v) = @_;
    die "$label must be a whole number of cents\n" unless defined $v && $v =~ /^\d+$/;
    return $v + 0;
}

# Adjusts one assessed loss. Returns a hash with each step and the final payable.
sub adjust {
    my ($loss, $sum_insured, $replacement, $deductible) = @_;
    $loss        = _whole('Loss', $loss);
    $sum_insured = _whole('Sum insured', $sum_insured);
    $replacement = _whole('Replacement value', $replacement);
    $deductible  = _whole('Deductible', $deductible);
    die "Sum insured must be positive\n" unless $sum_insured > 0;
    die "Replacement value must be positive\n" unless $replacement > 0;

    my $scaled = $loss;
    my $average_applied = 0;
    if ($sum_insured < $replacement) {
        # loss * sum / replacement, half-up, computed in integers to avoid float error.
        my $n = $loss * $sum_insured;
        $scaled = int(($n + int($replacement / 2)) / $replacement);
        $average_applied = 1;
    }
    my $capped = $scaled > $sum_insured ? $sum_insured : $scaled;
    my $after_deductible = $capped - $deductible;
    my $payable = $after_deductible < 0 ? 0 : $after_deductible;
    return {
        loss_cents            => $loss,
        average_applied       => $average_applied,
        after_average_cents   => $scaled,
        capped_cents          => $capped,
        deductible_cents      => $deductible,
        deductible_taken_cents => $capped - $payable,
        payable_cents         => $payable,
    };
}

# Ratio of insurance to value as a percentage in basis points (for the underwriting note).
sub insurance_ratio_bp {
    my ($sum_insured, $replacement) = @_;
    _whole('Sum insured', $sum_insured);
    _whole('Replacement value', $replacement);
    die "Replacement value must be positive\n" unless $replacement > 0;
    return int(($sum_insured * 10000 + int($replacement / 2)) / $replacement);
}

1;
