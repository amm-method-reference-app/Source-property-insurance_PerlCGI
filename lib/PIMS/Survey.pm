package PIMS::Survey;
# Property surveys. A surveyor inspects a property before cover is offered or renewed. A survey is
# booked for a working day (weekends and listed holidays are refused, using PIMS::Calendar), only
# one survey may be BOOKED on a property at a time, and the outcome is recorded only when the survey
# is completed. Cancelled and completed surveys are kept for the property's history.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Validate qw(required_text iso_date);
use PIMS::Audit;
use PIMS::DB;
use PIMS::Calendar;

our $MAX_AHEAD_DAYS = 365;

sub book {
    my ($dbh, $user, $property_id, $survey_on, $surveyor, $holidays) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    my $when = iso_date('Survey date', $survey_on);
    my $who = required_text('Surveyor', $surveyor, 80);
    my $prop = $dbh->selectrow_array(q{SELECT property_id FROM properties WHERE property_id = ?}, undef, $property_id);
    die "Property not found\n" unless defined $prop;
    die "Survey date must be a working day\n" unless PIMS::Calendar::is_working_day($when, $holidays // '');
    my $today = _today();
    die "Survey date is in the past\n" if $when lt $today;
    die "Survey date is more than $MAX_AHEAD_DAYS days ahead\n"
        if PIMS::Calendar::jdn(split /-/, $when) - PIMS::Calendar::jdn(split /-/, $today) > $MAX_AHEAD_DAYS;
    my ($open) = $dbh->selectrow_array(
        q{SELECT survey_id FROM surveys WHERE property_id = ? AND status = 'BOOKED'}, undef, $property_id);
    die "A survey is already booked for this property (id $open)\n" if $open;

    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO surveys (property_id, survey_on, surveyor, booked_by) VALUES (?,?,?,?)},
                 undef, $property_id, $when, $who, $user->{user_id});
        my $id = $dbh->last_insert_id(undef, undef, 'surveys', 'survey_id');
        PIMS::Audit::record($dbh, $user->{user_id}, 'survey.book', 'survey', $id);
        return $id;
    });
}

sub complete {
    my ($dbh, $user, $survey_id, $outcome) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    my $note = required_text('Outcome note', $outcome, 300);
    my $s = $dbh->selectrow_hashref(q{SELECT survey_id, status FROM surveys WHERE survey_id = ?}, undef, $survey_id);
    die "Survey not found\n" unless $s;
    die "Only a booked survey can be completed (it is " . $s->{status} . ")\n" unless $s->{status} eq 'BOOKED';
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{UPDATE surveys SET status = 'COMPLETED', outcome_note = ? WHERE survey_id = ?},
                 undef, $note, $survey_id);
        PIMS::Audit::record($dbh, $user->{user_id}, 'survey.complete', 'survey', $survey_id);
        return 1;
    });
}

sub cancel {
    my ($dbh, $user, $survey_id) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    my $s = $dbh->selectrow_hashref(q{SELECT survey_id, status FROM surveys WHERE survey_id = ?}, undef, $survey_id);
    die "Survey not found\n" unless $s;
    die "Only a booked survey can be cancelled (it is " . $s->{status} . ")\n" unless $s->{status} eq 'BOOKED';
    $dbh->do(q{UPDATE surveys SET status = 'CANCELLED' WHERE survey_id = ?}, undef, $survey_id);
    PIMS::Audit::record($dbh, $user->{user_id}, 'survey.cancel', 'survey', $survey_id);
    return 1;
}

sub for_property {
    my ($dbh, $user, $property_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(
        q{SELECT survey_id, survey_on, surveyor, status, outcome_note FROM surveys
          WHERE property_id = ? ORDER BY survey_on, survey_id}, { Slice => {} }, $property_id);
}

# Surveys booked on a given working day, across all properties (for the surveyor's day sheet).
sub day_sheet {
    my ($dbh, $user, $on) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $day = iso_date('Day', $on);
    return $dbh->selectall_arrayref(
        q{SELECT s.survey_id, s.surveyor, pr.address, pr.postcode, s.status
          FROM surveys s JOIN properties pr ON pr.property_id = s.property_id
          WHERE s.survey_on = ? AND s.status = 'BOOKED' ORDER BY s.surveyor, s.survey_id}, { Slice => {} }, $day);
}

sub _today {
    my @t = localtime;
    return sprintf('%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3]);
}

1;
