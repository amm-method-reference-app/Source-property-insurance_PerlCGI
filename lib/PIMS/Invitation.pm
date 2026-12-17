package PIMS::Invitation;
# Renewal invitations. Before a policy expires, the customer is invited to renew. The invitation
# gives a response deadline of a fixed number of working days (from the calendar, skipping weekends
# and listed holidays). A customer can accept or decline once; if no response arrives by the
# deadline the invitation is recorded as LAPSED by the batch run. Only BOUND policies are invited.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Validate qw(iso_date bounded_int in_list);
use PIMS::Audit;
use PIMS::DB;
use PIMS::Calendar;

our $RESPOND_WORKING_DAYS = 20;

sub send {
    my ($dbh, $user, $policy_id, $sent_on, $holidays) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    my $sent = iso_date('Sent date', $sent_on);
    my $pol = $dbh->selectrow_hashref(q{SELECT policy_id, status FROM policies WHERE policy_id = ?}, undef, $policy_id);
    die "Policy not found\n" unless $pol;
    die "Renewal invitations go only to BOUND policies\n" unless $pol->{status} eq 'BOUND';
    my $respond_by = PIMS::Calendar::add_working_days($sent, $RESPOND_WORKING_DAYS, $holidays // '');
    my ($dup) = $dbh->selectrow_array(
        q{SELECT invitation_id FROM renewal_invitations WHERE policy_id = ? AND sent_on = ?}, undef, $policy_id, $sent);
    die "This policy was already invited on $sent\n" if $dup;
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO renewal_invitations (policy_id, sent_on, respond_by) VALUES (?,?,?)},
                 undef, $policy_id, $sent, $respond_by);
        my $id = $dbh->last_insert_id(undef, undef, 'renewal_invitations', 'invitation_id');
        PIMS::Audit::record($dbh, $user->{user_id}, 'invitation.send', 'policy', $policy_id);
        return { invitation_id => $id, respond_by => $respond_by };
    });
}

sub respond {
    my ($dbh, $user, $invitation_id, $response, $on) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    in_list('Response', $response, qw(ACCEPTED DECLINED));
    my $date = iso_date('Response date', $on);
    my $inv = $dbh->selectrow_hashref(
        q{SELECT invitation_id, policy_id, respond_by, response FROM renewal_invitations WHERE invitation_id = ?},
        undef, $invitation_id);
    die "Invitation not found\n" unless $inv;
    die "This invitation already has a response (" . $inv->{response} . ")\n" if defined $inv->{response};
    die "The response deadline ($inv->{respond_by}) has passed\n" if $date gt $inv->{respond_by};
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{UPDATE renewal_invitations SET response = ?, responded_on = ? WHERE invitation_id = ? AND response IS NULL},
                 undef, $response, $date, $invitation_id);
        PIMS::Audit::record($dbh, $user->{user_id}, 'invitation.respond', 'policy', $inv->{policy_id});
        return $response;
    });
}

# Marks every unanswered invitation whose deadline is before $as_of as LAPSED. Returns the count.
# Run from the batch scheduler; a response already given is never changed.
sub lapse_overdue {
    my ($dbh, $user, $as_of) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    my $date = iso_date('As-of date', $as_of);
    my $n = $dbh->do(q{UPDATE renewal_invitations SET response = 'LAPSED', responded_on = ?
                       WHERE response IS NULL AND respond_by < ?}, undef, $date, $date);
    PIMS::Audit::record($dbh, $user->{user_id}, 'invitation.lapse', 'invitation', undef) if $n > 0;
    return $n + 0;
}

sub for_policy {
    my ($dbh, $user, $policy_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(
        q{SELECT invitation_id, sent_on, respond_by, response, responded_on FROM renewal_invitations
          WHERE policy_id = ? ORDER BY sent_on, invitation_id}, { Slice => {} }, $policy_id);
}

1;
