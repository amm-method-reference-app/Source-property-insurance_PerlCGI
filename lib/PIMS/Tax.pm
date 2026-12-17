package PIMS::Tax;
# Insurance premium tax. The rate is held in configuration in basis points (premium_tax_bp) and is
# a synthetic demo rate, not a real jurisdiction's rate. Tax is part of the gross premium: a
# gross-to-net split returns the premium excluding tax and the tax itself, both in whole cents,
# and the tax is posted to the ledger as a liability when the premium is recognised.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Money;
use PIMS::Ledger;

# Splits a gross (tax-inclusive) premium into net and tax. Rounds the tax half-up and gives the
# remainder to the net premium, so net + tax always equals gross exactly.
sub split_gross {
    my ($gross_cents, $rate_bp) = @_;
    die "Gross premium must be a whole number of cents\n" unless defined $gross_cents && $gross_cents =~ /^\d+$/;
    die "Tax rate must be between 0 and 5000 basis points\n"
        unless defined $rate_bp && $rate_bp =~ /^\d+$/ && $rate_bp <= 5000;
    # Tax inside a gross price: gross * rate / (10000 + rate), rounded half-up, in whole cents.
    my $n = $gross_cents * $rate_bp;
    my $d = 10000 + $rate_bp;
    my $tax = int(($n + int($d / 2)) / $d);
    my $net = $gross_cents - $tax;
    return { gross_cents => $gross_cents, net_cents => $net, tax_cents => $tax, rate_bp => $rate_bp };
}

# Tax on a net premium: rate applied directly, half-up.
sub tax_on_net {
    my ($net_cents, $rate_bp) = @_;
    die "Net premium must be a whole number of cents\n" unless defined $net_cents && $net_cents =~ /^\d+$/;
    die "Tax rate must be between 0 and 5000 basis points\n"
        unless defined $rate_bp && $rate_bp =~ /^\d+$/ && $rate_bp <= 5000;
    my $tax = PIMS::Money::percent_of($net_cents, $rate_bp);
    return { net_cents => $net_cents, tax_cents => $tax, gross_cents => $net_cents + $tax, rate_bp => $rate_bp };
}

# Posts the tax on a net premium to the ledger: premium income is debited to receivables for the
# tax portion, and the tax is credited to the premium tax payable account.
sub post_tax {
    my ($dbh, $user, $ref, $net_cents, $rate_bp, $posted_on) = @_;
    my $t = tax_on_net($net_cents, $rate_bp);
    return 0 if $t->{tax_cents} == 0;
    PIMS::Ledger::post($dbh, $user, $ref, "Premium tax at $rate_bp bp", $posted_on, [
        { account => 'RECEIVABLE',        debit  => $t->{tax_cents} },
        { account => 'PREMIUM_TAX_PAYABLE', credit => $t->{tax_cents} },
    ]);
    return $t->{tax_cents};
}

1;
