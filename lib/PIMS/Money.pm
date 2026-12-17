package PIMS::Money;
# Money is always held as integer cents. Strings are parsed strictly; floats are never used for storage.
use strict;
use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(parse_cents format_cents percent_of);

# Parse "1234.5", "1,234.56", "12" into integer cents. Dies on invalid input.
sub parse_cents {
    my ($text) = @_;
    die "Amount is required\n" unless defined $text;
    (my $s = $text) =~ s/,//g;
    $s =~ s/^\s+|\s+$//g;
    die "Amount '$text' is not a valid decimal amount\n"
        unless $s =~ /^-?\d+(?:\.\d{1,2})?$/;
    my ($whole, $frac) = split /\./, $s, 2;
    $frac = '' unless defined $frac;
    $frac .= '0' while length($frac) < 2;
    my $neg = $whole =~ /^-/;
    $whole =~ s/^-//;
    my $cents = $whole * 100 + $frac;
    return $neg ? -$cents : $cents;
}

sub format_cents {
    my ($cents) = @_;
    $cents = 0 unless defined $cents;
    my $sign = $cents < 0 ? '-' : '';
    my $abs = abs $cents;
    my $whole = int($abs / 100);
    my $frac  = sprintf('%02d', $abs % 100);
    my $grouped = reverse join(',', unpack('(A3)*', reverse $whole));
    return sprintf('%s%s.%s', $sign, $grouped, $frac);
}

# Integer percentage of an amount in cents, rounded half-up, using integer arithmetic.
sub percent_of {
    my ($cents, $basis_points) = @_;   # basis points: 1% = 100
    my $n = $cents * $basis_points;
    return $n >= 0 ? int(($n + 5000) / 10000) : -int((-$n + 5000) / 10000);
}

1;
