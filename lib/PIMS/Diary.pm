package PIMS::Diary;
# Diary: follow-up reminders a user sets against a customer, policy, claim or complaint.
# A user sees and completes only their own entries; an ADMIN can see all of them.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Validate qw(iso_date required_text in_list);
use PIMS::DB;

my %TABLE_OF = (
    CUSTOMER  => ['customers', 'customer_id'],
    POLICY    => ['policies', 'policy_id'],
    CLAIM     => ['claims', 'claim_id'],
    COMPLAINT => ['complaints', 'complaint_id'],
);

sub add_entry {
    my ($dbh, $user, %a) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $entity = in_list('Entity', $a{entity}, sort keys %TABLE_OF);
    die "Entity id is required\n" unless ($a{entity_id} // '') =~ /^\d+$/;
    my ($table, $key) = @{ $TABLE_OF{$entity} };
    my $exists = $dbh->selectrow_array("SELECT $key FROM $table WHERE $key = ?", undef, $a{entity_id});
    die "$entity not found\n" unless defined $exists;
    iso_date('Follow-up date', $a{follow_up_on});
    my $note = required_text('Diary note', $a{note}, 300);
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO diary_entries (owner_user_id, entity, entity_id, follow_up_on, note) VALUES (?,?,?,?,?)},
                 undef, $user->{user_id}, $entity, $a{entity_id}, $a{follow_up_on}, $note);
        my $id = $dbh->last_insert_id(undef, undef, 'diary_entries', 'diary_id');
        PIMS::Audit::record($dbh, $user->{user_id}, 'diary.add', 'diary', $id);
        return $id;
    });
}

# Open entries due on or before $as_of, for the signed-in user (all users for ADMIN).
sub due_entries {
    my ($dbh, $user, $as_of) = @_;
    PIMS::Security::authorize($user, 'report.read');
    iso_date('As-of date', $as_of);
    my $owner_clause = $user->{role} eq 'ADMIN' ? '1=1' : 'd.owner_user_id = ?';
    my @args = ($as_of);
    push @args, $user->{user_id} unless $user->{role} eq 'ADMIN';
    return $dbh->selectall_arrayref(
        qq{SELECT d.diary_id, d.entity, d.entity_id, d.follow_up_on, d.note, u.username
           FROM diary_entries d JOIN users u ON u.user_id = d.owner_user_id
           WHERE d.status = 'OPEN' AND d.follow_up_on <= ? AND $owner_clause
           ORDER BY d.follow_up_on, d.diary_id},
        { Slice => {} }, @args);
}

sub complete_entry {
    my ($dbh, $user, $diary_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    die "Diary id is required\n" unless ($diary_id // '') =~ /^\d+$/;
    my $d = $dbh->selectrow_hashref(q{SELECT diary_id, owner_user_id, status FROM diary_entries WHERE diary_id = ?},
                                    undef, $diary_id);
    die "Diary entry not found\n" unless $d;
    die "This entry belongs to another user\n" unless $d->{owner_user_id} == $user->{user_id} || $user->{role} eq 'ADMIN';
    die "Entry is already done\n" if $d->{status} eq 'DONE';
    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->do(q{UPDATE diary_entries SET status = 'DONE' WHERE diary_id = ? AND status = 'OPEN'},
                            undef, $diary_id);
        die "Entry changed concurrently\n" unless $rows == 1;
        PIMS::Audit::record($dbh, $user->{user_id}, 'diary.done', 'diary', $diary_id);
        return 1;
    });
}

1;
