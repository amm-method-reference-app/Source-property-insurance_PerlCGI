package PIMS::Sessions;
# Session administration and login review. An ADMIN can see who is signed in and end a session.
# Expired sessions are purged. The login log is reviewed to spot repeated failures on one name.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Validate qw(bounded_int);
use PIMS::DB;

sub active_sessions {
    my ($dbh, $user, $now) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    return $dbh->selectall_arrayref(
        q{SELECT s.session_id, u.username, u.role, s.created_at, s.expires_at
          FROM sessions s JOIN users u ON u.user_id = s.user_id
          WHERE s.expires_at > ? ORDER BY s.created_at DESC},
        { Slice => {} }, $now);
}

# Ends one session. An admin cannot end their own current session from here (use log out).
sub end_session {
    my ($dbh, $user, $session_id, $current_session) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    die "Session id is required\n" unless defined $session_id && $session_id =~ /^[0-9a-f]{40}$/;
    die "Use Log out to end your own session\n" if defined $current_session && $session_id eq $current_session;
    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->do(q{DELETE FROM sessions WHERE session_id = ?}, undef, $session_id);
        die "Session not found\n" unless $rows == 1;
        PIMS::Audit::record($dbh, $user->{user_id}, 'session.end', 'session', substr($session_id, 0, 8));
        return 1;
    });
}

# Removes sessions whose expiry has passed. Returns the number removed.
sub purge_expired {
    my ($dbh, $user, $now) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    my $n = $dbh->do(q{DELETE FROM sessions WHERE expires_at <= ?}, undef, $now);
    PIMS::Audit::record($dbh, $user->{user_id}, 'session.purge', 'session', undef) if $n > 0;
    return $n + 0;
}

# Usernames with at least $threshold failed attempts in the login log.
sub suspicious_logins {
    my ($dbh, $user, $threshold) = @_;
    PIMS::Security::authorize($user, 'audit.read');
    bounded_int('Threshold', $threshold, 1, 1000);
    return $dbh->selectall_arrayref(
        q{SELECT username, COUNT(*) AS failures, MAX(logged_at) AS last_seen FROM login_log
          WHERE outcome IN ('BAD_PASSWORD','LOCKED','UNKNOWN_USER')
          GROUP BY username HAVING COUNT(*) >= CAST(? AS INTEGER) ORDER BY failures DESC, username},
        { Slice => {} }, $threshold + 0);
}

1;
