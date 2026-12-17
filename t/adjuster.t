#!/usr/bin/perl
# Tests for loss adjustment: average clause scaling and rounding, the cap at sum insured, deductible
# taken after scaling, the zero floor, input validation, and the insurance-to-value ratio.
# Pure arithmetic, no database. Run: perl t/adjuster.t
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use Test::More;
use PIMS::Adjuster;

# Fully insured: no average clause.
my $full = PIMS::Adjuster::adjust(1000000, 10000000, 10000000, 50000);
is($full->{average_applied}, 0, 'no average clause when fully insured');
is($full->{after_average_cents}, 1000000, 'loss unchanged when fully insured');
is($full->{payable_cents}, 950000, 'deductible taken from a fully insured loss');
is($full->{deductible_taken_cents}, 50000, 'deductible taken is the deductible');

# Underinsured by half: average clause halves the loss before the deductible.
my $half = PIMS::Adjuster::adjust(1000000, 5000000, 10000000, 50000);
is($half->{average_applied}, 1, 'average clause applied when underinsured');
is($half->{after_average_cents}, 500000, 'half-insured halves the loss');
is($half->{payable_cents}, 450000, 'deductible comes after the average clause');

# Rounding half-up: loss 1 cent at 1/3 insured ratio -> 0.333 -> 0; loss 3 cents -> 1 cent.
my $tiny = PIMS::Adjuster::adjust(3, 1, 3, 0);
is($tiny->{after_average_cents}, 1, 'average clause rounds half-up to whole cents');
my $r2 = PIMS::Adjuster::adjust(1, 1, 3, 0);
is($r2->{after_average_cents}, 0, 'a fraction of a cent rounds down');

# Cap at sum insured: a loss bigger than the sum insured pays no more than the sum insured.
my $over = PIMS::Adjuster::adjust(9000000, 5000000, 5000000, 0);
is($over->{capped_cents}, 5000000, 'payable is capped at the sum insured');
is($over->{payable_cents}, 5000000, 'capped amount is paid with no deductible');

# Deductible larger than the loss: payable floors at zero, and the deductible taken is the loss.
my $small = PIMS::Adjuster::adjust(20000, 10000000, 10000000, 50000);
is($small->{payable_cents}, 0, 'payable never goes negative');
is($small->{deductible_taken_cents}, 20000, 'only the loss can be taken as deductible');

# Zero loss.
my $none = PIMS::Adjuster::adjust(0, 10000000, 10000000, 50000);
is($none->{payable_cents}, 0, 'zero loss pays nothing');

# Consistency: payable + deductible taken always equals the capped amount.
my $ok = 1;
for my $loss (0, 1, 999, 500000, 9999999, 25000000) {
    for my $sum (1000, 4000000, 10000000) {
        my $r = PIMS::Adjuster::adjust($loss, $sum, 10000000, 50000);
        $ok = 0 unless $r->{payable_cents} + $r->{deductible_taken_cents} == $r->{capped_cents};
        $ok = 0 if $r->{payable_cents} < 0 || $r->{payable_cents} > $sum;
    }
}
ok($ok, 'payable plus deductible equals the capped amount, and payable stays within the sum insured');

# Input validation.
eval { PIMS::Adjuster::adjust(-1, 1, 1, 0) };
like($@, qr/Loss must be a whole number/, 'negative loss refused');
eval { PIMS::Adjuster::adjust(100, 0, 1, 0) };
like($@, qr/Sum insured must be positive/, 'zero sum insured refused');
eval { PIMS::Adjuster::adjust(100, 1, 0, 0) };
like($@, qr/Replacement value must be positive/, 'zero replacement value refused');
eval { PIMS::Adjuster::adjust('12.50', 1, 1, 0) };
like($@, qr/whole number of cents/, 'decimal loss refused, not truncated');
eval { PIMS::Adjuster::adjust(100, 1, 1, undef) };
like($@, qr/Deductible must be a whole number/, 'missing deductible refused');

# Insurance-to-value ratio in basis points.
is(PIMS::Adjuster::insurance_ratio_bp(5000000, 10000000), 5000, 'half-insured is 5000 basis points');
is(PIMS::Adjuster::insurance_ratio_bp(10000000, 10000000), 10000, 'fully insured is 10000 basis points');
is(PIMS::Adjuster::insurance_ratio_bp(0, 10000000), 0, 'uninsured is zero');
eval { PIMS::Adjuster::insurance_ratio_bp(1, 0) };
like($@, qr/Replacement value must be positive/, 'ratio with zero value refused');

done_testing();
