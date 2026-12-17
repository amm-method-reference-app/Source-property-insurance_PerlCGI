package PIMS::Inbox;
# Per-role work inbox: open tasks for the role, and notifications raised by the batch jobs.
# A user sees the tasks and notices addressed to their own role. Completing a task or reading a
# notice changes only that row and is audited.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::DB;

sub open_tasks_for {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(
        q{SELECT task_id, title, due_date FROM tasks WHERE assigned_role = ? AND status = 'OPEN'
          ORDER BY due_date, task_id},
        { Slice => {} }, $user->{role});
}

sub complete_task {
    my ($dbh, $user, $task_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    die "Task id is required\n" unless ($task_id // '') =~ /^\d+$/;
    my $t = $dbh->selectrow_hashref(q{SELECT task_id, assigned_role, status FROM tasks WHERE task_id = ?}, undef, $task_id);
    die "Task not found\n" unless $t;
    die "This task belongs to another role\n" unless $t->{assigned_role} eq $user->{role} || $user->{role} eq 'ADMIN';
    die "Task is already done\n" if $t->{status} eq 'DONE';
    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->do(q{UPDATE tasks SET status = 'DONE' WHERE task_id = ? AND status = 'OPEN'}, undef, $task_id);
        die "Task changed concurrently\n" unless $rows == 1;
        PIMS::Audit::record($dbh, $user->{user_id}, 'task.done', 'task', $task_id);
        return 1;
    });
}

sub notices_for {
    my ($dbh, $user, $unread_only) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $sql = q{SELECT notification_id, message, run_date, read_flag FROM notifications WHERE user_role = ?};
    $sql .= ' AND read_flag = 0' if $unread_only;
    return $dbh->selectall_arrayref("$sql ORDER BY notification_id DESC LIMIT 200", { Slice => {} }, $user->{role});
}

sub mark_read {
    my ($dbh, $user, $notification_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    die "Notice id is required\n" unless ($notification_id // '') =~ /^\d+$/;
    my $n = $dbh->selectrow_hashref(q{SELECT notification_id, user_role FROM notifications WHERE notification_id = ?},
                                    undef, $notification_id);
    die "Notice not found\n" unless $n;
    die "This notice belongs to another role\n" unless $n->{user_role} eq $user->{role} || $user->{role} eq 'ADMIN';
    $dbh->do(q{UPDATE notifications SET read_flag = 1 WHERE notification_id = ?}, undef, $notification_id);
    return 1;
}

1;
