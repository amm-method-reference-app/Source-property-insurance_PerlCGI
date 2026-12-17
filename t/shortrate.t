#!/usr/bin/perl
# Tests for short-rate cancellation: elapsed proportion, band boundaries, refund arithmetic, the
# penalty against pro-rata, cancellation before the start, after the end, and input validation.
# Pure calculation, no database. Run: perl t/shortrate.t
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use Test::More;
use PIMS::ShortRate;

# Elapsed proportion. Term 2026-01-01 to 2027-01-01 is 365 days.
is(PIMS::ShortRate::elapsed_bp('2026-01-01', '2027-01-01', '2026-01-01'), 0, 'nothing elapsed on the start date');
is(PIMS::ShortRate::elapsed_bp('2026-01-01', '2027-01-01', '2025-12-01'), 0, 'cancel before start elapses nothing');
is(PIMS::ShortRate::elapsed_bp('2026-01-01', '2027-01-01', '2026-01-11'), 273, '10 days is 273 basis points, rounded down');
is(PIMS::ShortRate::elapsed_bp('2026-01-01', '2027-01-01', '2028-01-01'), 10000, 'cancel after end caps at the full term');
eval { PIMS::ShortRate::elapsed_bp('2026-01-01', '2026-01-01', '2026-01-01') };
like($@, qr/Policy term must be positive/, 'zero-length term refused');

# Bands and their upper bounds.
is(PIMS::ShortRate::retained_bp(0), 3000, 'zero elapsed retains the first band');
is(PIMS::ShortRate::retained_bp(1000), 3000, 'exactly 10% elapsed is in the first band');
is(PIMS::ShortRate::retained_bp(1001), 4000, 'just over 10% moves to the second band');
is(PIMS::ShortRate::retained_bp(2500), 4000, 'exactly 25% elapsed is still the second band');
is(PIMS::ShortRate::retained_bp(5000), 6000, 'exactly 50% elapsed is the third band');
is(PIMS::ShortRate::retained_bp(7500), 8000, 'exactly 75% elapsed is the fourth band');
is(PIMS::ShortRate::retained_bp(7501), 10000, 'beyond 75% the full premium is retained');
is(PIMS::ShortRate::retained_bp(10000), 10000, 'whole term elapsed retains the full premium');
eval { PIMS::ShortRate::retained_bp(10001) };
like($@, qr/between 0 and 10000/, 'elapsed above the term refused');

# Refund arithmetic. Premium 1,200.00, cancelled 1 April (about 24.6%, third-band-up to 25%): 40% kept.
my $r = PIMS::ShortRate::refund(120000, '2026-01-01', '2027-01-01', '2026-04-01');
is($r->{elapsed_bp}, 2465, 'elapsed proportion for 1 April');
is($r->{retained_bp}, 4000, 'the 25% band keeps 40%');
is($r->{retained_cents}, 48000, 'retained share is 480.00');
is($r->{refund_cents}, 72000, 'refund is the premium less the retained share');

# Full-term retention means no refund.
my $late = PIMS::ShortRate::refund(120000, '2026-01-01', '2027-01-01', '2026-11-01');
is($late->{refund_cents}, 0, 'cancelled late in the term, nothing is refunded');

# Cancelling at the start: full penalty band, the largest refund.
my $early = PIMS::ShortRate::refund(120000, '2026-01-01', '2027-01-01', '2026-01-01');
is($early->{refund_cents}, 84000, 'cancelled on day one, 70% is refunded');

# Short-rate never refunds more than pro-rata would. On 1 April pro-rata refunds about 75%.
ok($r->{refund_cents} < 90000, 'short-rate refund is below the pro-rata share for the same date');

# Rounding of the retained share is half-up in whole cents.
my $odd = PIMS::ShortRate::refund(1, '2026-01-01', '2027-01-01', '2026-01-01');
is($odd->{retained_cents} + $odd->{refund_cents}, 1, 'retained plus refund always equals the premium');
my $sum_ok = 1;
for my $p (0, 1, 999, 120000, 9999999) {
    for my $c ('2026-01-01', '2026-03-15', '2026-07-02', '2026-12-31') {
        my $x = PIMS::ShortRate::refund($p, '2026-01-01', '2027-01-01', $c);
        $sum_ok = 0 unless $x->{retained_cents} + $x->{refund_cents} == $p;
        $sum_ok = 0 if $x->{refund_cents} < 0;
    }
}
ok($sum_ok, 'retained plus refund equals the premium across sampled inputs, and no refund is negative');

eval { PIMS::ShortRate::refund(-5, '2026-01-01', '2027-01-01', '2026-02-01') };
like($@, qr/whole number of cents/, 'negative premium refused');

done_testing();
