package PIMS::Validate;
# Shared input validators. Every function either returns the cleaned value or dies with a
# user-safe message. Business modules call these before touching the database.
use strict;
use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(
    trim required_text iso_date ensure_int in_list max_len postcode_ok email_ok phone_ok
    bounded_int money_text
);

sub trim {
    my ($s) = @_;
    $s = '' unless defined $s;
    $s =~ s/^\s+|\s+$//g;
    return $s;
}

sub required_text {
    my ($label, $value, $max) = @_;
    my $v = trim($value);
    die "$label is required\n" unless length $v;
    die "$label is too long (max $max)\n" if defined $max && length $v > $max;
    return $v;
}

sub iso_date {
    my ($label, $value) = @_;
    my $v = trim($value);
    die "$label must be a date in YYYY-MM-DD form\n" unless $v =~ /^(\d{4})-(\d{2})-(\d{2})$/;
    my ($y, $m, $d) = ($1, $2, $3);
    die "$label is not a real calendar date\n"
        unless $m >= 1 && $m <= 12 && $d >= 1 && $d <= _days_in_month($y, $m);
    return $v;
}

sub _days_in_month {
    my ($y, $m) = @_;
    return 29 if $m == 2 && (($y % 4 == 0 && $y % 100 != 0) || $y % 400 == 0);
    return (31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31)[$m - 1];
}

sub ensure_int {
    my ($label, $value) = @_;
    my $v = trim($value);
    die "$label must be a whole number\n" unless $v =~ /^\d+$/;
    return $v + 0;
}

sub bounded_int {
    my ($label, $value, $min, $max) = @_;
    my $n = ensure_int($label, $value);
    die "$label must be between $min and $max\n" if $n < $min || $n > $max;
    return $n;
}

sub in_list {
    my ($label, $value, @allowed) = @_;
    my $v = defined $value ? $value : '';
    die "$label must be one of: " . join(', ', @allowed) . "\n"
        unless grep { $_ eq $v } @allowed;
    return $v;
}

sub max_len {
    my ($label, $value, $max) = @_;
    my $v = defined $value ? $value : '';
    die "$label is too long (max $max)\n" if length $v > $max;
    return $v;
}

sub postcode_ok {
    my ($value) = @_;
    my $v = uc trim($value);
    $v =~ s/\s+/ /g;
    die "Postcode is required\n" unless length $v;
    die "Postcode must be 2 to 8 letters, digits or spaces\n" unless $v =~ /^[A-Z0-9 ]{2,8}$/;
    return $v;
}

sub email_ok {
    my ($value) = @_;
    my $v = trim($value);
    return '' unless length $v;
    die "Email looks invalid\n" unless $v =~ /^[^@\s]+@[^@\s]+\.[^@\s]+$/ && length $v <= 120;
    return $v;
}

sub phone_ok {
    my ($value) = @_;
    my $v = trim($value);
    return '' unless length $v;
    die "Phone may contain only digits, spaces, + and -\n" unless $v =~ /^[0-9+ \-]{6,20}$/;
    return $v;
}

# Money text to integer cents, with a sensible positive-or-zero rule for each caller.
sub money_text {
    my ($label, $value, $allow_zero) = @_;
    require PIMS::Money;
    my $cents = eval { PIMS::Money::parse_cents($value) };
    die "$label: " . ($@ =~ s/\n//r) . "\n" if $@;
    die "$label must be " . ($allow_zero ? 'zero or positive' : 'positive') . "\n"
        if $allow_zero ? $cents < 0 : $cents <= 0;
    return $cents;
}

1;
