#!/usr/bin/perl
# Tests for the business-day calendar: weekdays, Julian round trips across leap years and century
# boundaries, weekend and holiday skipping, working-day addition and counting, and validation.
# Pure calculation, no database. Run: perl t/calendar.t
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use Test::More;
use PIMS::Calendar;

# Weekdays (ISO: Monday = 1).
is(PIMS::Calendar::weekday('2026-12-14'), 1, '2026-12-14 is a Monday');
is(PIMS::Calendar::weekday('2026-12-16'), 3, '2026-12-16 is a Wednesday');
is(PIMS::Calendar::weekday('2026-12-20'), 7, '2026-12-20 is a Sunday');
is(PIMS::Calendar::weekday('2000-01-01'), 6, '2000-01-01 was a Saturday');

# Julian round trips, including leap days and century years.
for my $d ('2000-02-29', '2024-02-29', '1900-03-01', '2100-03-01', '2026-12-31', '2027-01-01') {
    my ($y, $m, $dd) = split /-/, $d;
    is(PIMS::Calendar::from_jdn(PIMS::Calendar::jdn($y + 0, $m + 0, $dd + 0)), $d, "round trip $d");
}
is(PIMS::Calendar::jdn(2026, 1, 1) - PIMS::Calendar::jdn(2025, 1, 1), 365, 'a non-leap year has 365 days');
is(PIMS::Calendar::jdn(2025, 1, 1) - PIMS::Calendar::jdn(2024, 1, 1), 366, 'the year 2024 (leap) has 366 days');

# Working days and holidays.
my $hol = '2026-12-25, 2026-12-28';
ok(PIMS::Calendar::is_working_day('2026-12-16', $hol), 'an ordinary Wednesday is a working day');
ok(!PIMS::Calendar::is_working_day('2026-12-19', $hol), 'a Saturday is not a working day');
ok(!PIMS::Calendar::is_working_day('2026-12-25', $hol), 'a listed holiday is not a working day');
ok(PIMS::Calendar::is_working_day('2026-12-24', $hol), 'the day before a holiday is a working day');

is(PIMS::Calendar::next_working_day('2026-12-19', ''), '2026-12-21', 'Saturday moves to the Monday');
is(PIMS::Calendar::next_working_day('2026-12-16', ''), '2026-12-16', 'a working day stays put');
is(PIMS::Calendar::next_working_day('2026-12-25', $hol), '2026-12-29',
   'Christmas Day (Friday) and the weekend and Monday 28th holiday skip to Tuesday 29th');

# Adding working days.
is(PIMS::Calendar::add_working_days('2026-12-16', 0, ''), '2026-12-16', 'zero working days keeps a working day');
is(PIMS::Calendar::add_working_days('2026-12-18', 1, ''), '2026-12-21', 'Friday plus one working day is Monday');
is(PIMS::Calendar::add_working_days('2026-12-18', 5, ''), '2026-12-25', 'Friday plus five working days is the next Friday');
is(PIMS::Calendar::add_working_days('2026-12-18', 5, '2026-12-21'), '2026-12-28',
   'a holiday in the span pushes the result by one day');
is(PIMS::Calendar::add_working_days('2026-12-24', 1, $hol), '2026-12-29',
   'adding from before a holiday skips it and the weekend');
eval { PIMS::Calendar::add_working_days('2026-12-16', -1, '') };
like($@, qr/whole number/, 'negative working days refused');

# Counting working days.
is(PIMS::Calendar::working_days_between('2026-12-14', '2026-12-18', ''), 4,
   'Monday to Friday counts the four days after Monday');
is(PIMS::Calendar::working_days_between('2026-12-18', '2026-12-21', ''), 1,
   'Friday to Monday counts one working day');
is(PIMS::Calendar::working_days_between('2026-12-18', '2026-12-18', ''), 0,
   'a day to itself counts none');
is(PIMS::Calendar::working_days_between('2026-12-14', '2026-12-31', $hol), 11,
   'a holiday inside the range is not counted');
eval { PIMS::Calendar::working_days_between('2026-12-18', '2026-12-14', '') };
like($@, qr/before From date/, 'reversed range refused');

# Consistency: counting then adding returns to the same working day.
my $ok = 1;
for my $n (1 .. 20) {
    my $end = PIMS::Calendar::add_working_days('2026-11-02', $n, $hol);
    $ok = 0 unless PIMS::Calendar::working_days_between('2026-11-02', $end, $hol) == $n;
}
ok($ok, 'adding n working days then counting back gives n');

# Validation.
eval { PIMS::Calendar::weekday('2026-02-30') };
like($@, qr/not a real calendar date/, 'impossible date refused');
eval { PIMS::Calendar::is_working_day('2026-12-16', '2026-13-01') };
like($@, qr/Holiday is not a real calendar date/, 'an impossible holiday date is refused');

done_testing();
