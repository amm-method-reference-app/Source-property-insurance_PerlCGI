package PIMS::Calendar;
# Business-day calendar for regulatory deadlines. A working day is Monday to Friday and not on the
# holiday list. The holiday list is configured per deployment (a comma-separated list of ISO dates
# in the holidays setting) so nothing here hard-codes a country's bank holidays. Weekdays are found
# from the Julian day number, which avoids time-zone and daylight-saving problems.
use strict;
use warnings;
use PIMS::Validate qw(iso_date);

# Julian day number from a Gregorian date.
sub jdn {
    my ($y, $m, $d) = @_;
    my $a = int((14 - $m) / 12);
    my $yy = $y + 4800 - $a;
    my $mm = $m + 12 * $a - 3;
    return $d + int((153 * $mm + 2) / 5) + 365 * $yy + int($yy / 4) - int($yy / 100) + int($yy / 400) - 32045;
}

# Gregorian date from a Julian day number.
sub from_jdn {
    my ($j) = @_;
    my $a = $j + 32044;
    my $b = int((4 * $a + 3) / 146097);
    my $c = $a - int(146097 * $b / 4);
    my $d = int((4 * $c + 3) / 1461);
    my $e = $c - int(1461 * $d / 4);
    my $m = int((5 * $e + 2) / 153);
    my $day = $e - int((153 * $m + 2) / 5) + 1;
    my $month = $m + 3 - 12 * int($m / 10);
    my $year = 100 * $b + $d - 4800 + int($m / 10);
    return sprintf('%04d-%02d-%02d', $year, $month, $day);
}

# Parses "YYYY-MM-DD" into its parts, after validating it as a real calendar date.
sub _parts {
    my ($label, $value) = @_;
    my $v = iso_date($label, $value);
    my ($y, $m, $d) = split /-/, $v;
    return ($y + 0, $m + 0, $d + 0);
}

# 1 (Monday) to 7 (Sunday), ISO numbering.
sub weekday {
    my ($date) = @_;
    my @p = _parts('Date', $date);
    my $j = jdn(@p);
    # jdn mod 7 is 0 for Monday, so add one to get ISO numbering (Monday = 1 ... Sunday = 7).
    return ($j % 7) + 1;
}

sub _holiday_set {
    my ($holidays) = @_;
    my %set;
    for my $h (grep { length } map { s/^\s+|\s+$//gr } split /,/, ($holidays // '')) {
        my $v = iso_date('Holiday', $h);
        $set{$v} = 1;
    }
    return \%set;
}

sub is_working_day {
    my ($date, $holidays) = @_;
    my $wd = weekday($date);
    return 0 if $wd >= 6;
    return 0 if _holiday_set($holidays)->{ iso_date('Date', $date) };
    return 1;
}

# The first working day on or after the given date.
sub next_working_day {
    my ($date, $holidays) = @_;
    my $set = _holiday_set($holidays);
    my @p = _parts('Date', $date);
    my $j = jdn(@p);
    while (1) {
        my $iso = from_jdn($j);
        my $wd = ($j % 7) + 1;
        return $iso unless $wd >= 6 || $set->{$iso};
        $j++;
    }
}

# Adds a number of working days to a date. Zero returns the date unchanged when it is a working
# day, or the next working day otherwise.
sub add_working_days {
    my ($date, $n, $holidays) = @_;
    die "Working days must be a whole number\n" unless defined $n && $n =~ /^\d+$/;
    my $set = _holiday_set($holidays);
    my @p = _parts('Date', $date);
    my $j = jdn(@p);
    my $left = $n;
    while (1) {
        my $iso = from_jdn($j);
        my $wd = ($j % 7) + 1;
        my $working = !($wd >= 6 || $set->{$iso});
        if ($working) {
            return $iso if $left == 0;
            $left--;
        }
        $j++;
    }
}

# Number of working days strictly after $from up to and including $to.
sub working_days_between {
    my ($from, $to, $holidays) = @_;
    my $set = _holiday_set($holidays);
    my @a = _parts('From date', $from);
    my @b = _parts('To date', $to);
    my ($ja, $jb) = (jdn(@a), jdn(@b));
    die "To date is before From date\n" if $jb < $ja;
    my $count = 0;
    for my $j ($ja + 1 .. $jb) {
        my $iso = from_jdn($j);
        my $wd = ($j % 7) + 1;
        $count++ unless $wd >= 6 || $set->{$iso};
    }
    return $count;
}

1;
