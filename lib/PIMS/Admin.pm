package PIMS::Admin;
# User and role administration, password change and reset, lookups and system information.
# Only ADMIN may manage users. Passwords are stored as salt + PBKDF2 hash; never logged.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::DB;

my @ROLES = qw(ADMIN UNDERWRITER CLAIMS BILLING VIEWER);

sub _valid_username {
    my ($u) = @_;
    return defined $u && $u =~ /^[a-z][a-z0-9_]{2,31}$/;
}

sub _check_password {
    my ($pw) = @_;
    die "Password must be at least 8 characters\n" unless defined $pw && length $pw >= 8;
    die "Password must contain a letter and a digit\n" unless $pw =~ /[A-Za-z]/ && $pw =~ /\d/;
}

sub create_user {
    my ($dbh, $user, %a) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    my $name = $a{username} // '';
    die "Username must be 3-32 lowercase letters, digits or underscores\n" unless _valid_username($name);
    die "Unknown role\n" unless grep { $_ eq ($a{role} // '') } @ROLES;
    my $full = $a{full_name} // '';
    $full =~ s/^\s+|\s+$//g;
    die "Full name is required\n" unless length $full;
    _check_password($a{password});
    my ($exists) = $dbh->selectrow_array(q{SELECT user_id FROM users WHERE username = ?}, undef, $name);
    die "Username already exists\n" if $exists;

    my ($salt, $hash) = PIMS::Security::hash_password($a{password});
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash, must_change_password)
                   VALUES (?,?,?,?,?,1)}, undef, $name, $full, $a{role}, $salt, $hash);
        my $id = $dbh->last_insert_id(undef, undef, 'users', 'user_id');
        PIMS::Audit::record($dbh, $user->{user_id}, 'user.create', 'user', $id);
        return $id;
    });
}

sub set_role {
    my ($dbh, $user, $target_id, $role) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    die "Unknown role\n" unless grep { $_ eq ($role // '') } @ROLES;
    die "You cannot change your own role\n" if $target_id == $user->{user_id};
    my ($exists) = $dbh->selectrow_array(q{SELECT user_id FROM users WHERE user_id = ?}, undef, $target_id);
    die "User not found\n" unless $exists;
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{UPDATE users SET role = ? WHERE user_id = ?}, undef, $role, $target_id);
        PIMS::Audit::record($dbh, $user->{user_id}, 'user.set_role', 'user', $target_id);
        return $role;
    });
}

sub set_active {
    my ($dbh, $user, $target_id, $active) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    die "You cannot disable your own account\n" if $target_id == $user->{user_id} && !$active;
    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->do(q{UPDATE users SET active = ? WHERE user_id = ?}, undef, $active ? 1 : 0, $target_id);
        die "User not found\n" unless $rows == 1;
        # Disabling an account also ends its sessions.
        $dbh->do(q{DELETE FROM sessions WHERE user_id = ?}, undef, $target_id) unless $active;
        PIMS::Audit::record($dbh, $user->{user_id}, $active ? 'user.enable' : 'user.disable', 'user', $target_id);
        return $active ? 1 : 0;
    });
}

# Password reset by an ADMIN: sets a temporary password and forces a change at next login.
sub reset_password {
    my ($dbh, $user, $target_id, $temp) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    _check_password($temp);
    my ($salt, $hash) = PIMS::Security::hash_password($temp);
    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->do(q{UPDATE users SET password_salt = ?, password_hash = ?, must_change_password = 1,
                              failed_logins = 0, locked_until = NULL WHERE user_id = ?},
                            undef, $salt, $hash, $target_id);
        die "User not found\n" unless $rows == 1;
        $dbh->do(q{DELETE FROM sessions WHERE user_id = ?}, undef, $target_id);
        PIMS::Audit::record($dbh, $user->{user_id}, 'user.reset_password', 'user', $target_id);
        return 1;
    });
}

# A signed-in user changes their own password; they must supply the current one.
sub change_password {
    my ($dbh, $user, $current, $new) = @_;
    my $row = $dbh->selectrow_hashref(q{SELECT password_salt, password_hash FROM users WHERE user_id = ?},
                                      undef, $user->{user_id});
    die "User not found\n" unless $row;
    die "Current password is incorrect\n"
        unless PIMS::Security::verify_password($current // '', $row->{password_salt}, $row->{password_hash});
    _check_password($new);
    die "New password must differ from the current one\n" if $current eq $new;
    # Refuse reuse of any of the last five passwords (history is kept in password_history).
    my $recent = $dbh->selectall_arrayref(
        q{SELECT password_salt, password_hash FROM password_history WHERE user_id = ?
          ORDER BY history_id DESC LIMIT 5}, undef, $user->{user_id});
    for my $old (@$recent) {
        die "New password was used recently; choose a different one\n"
            if PIMS::Security::verify_password($new, $old->[0], $old->[1]);
    }
    my ($salt, $hash) = PIMS::Security::hash_password($new);
    return PIMS::DB::transact($dbh, sub {
        # Keep the outgoing credential so reuse can be refused later.
        $dbh->do(q{INSERT INTO password_history (user_id, password_salt, password_hash) VALUES (?,?,?)},
                 undef, $user->{user_id}, $row->{password_salt}, $row->{password_hash});
        $dbh->do(q{UPDATE users SET password_salt = ?, password_hash = ?, must_change_password = 0 WHERE user_id = ?},
                 undef, $salt, $hash, $user->{user_id});
        PIMS::Audit::record($dbh, $user->{user_id}, 'user.change_password', 'user', $user->{user_id});
        return 1;
    });
}

sub list_users {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    return $dbh->selectall_arrayref(
        q{SELECT user_id, username, full_name, role, active, must_change_password FROM users ORDER BY username},
        { Slice => {} });
}

sub lookups {
    my ($dbh, $category) = @_;
    return $dbh->selectall_arrayref(q{SELECT code, label FROM lookups WHERE category = ? ORDER BY code},
                                    { Slice => {} }, $category);
}

sub system_info {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my %info;
    ($info{users}) = $dbh->selectrow_array(q{SELECT COUNT(*) FROM users});
    ($info{active_sessions}) = $dbh->selectrow_array(q{SELECT COUNT(*) FROM sessions});
    ($info{last_job}) = $dbh->selectrow_array(q{SELECT job_name || ' ' || status || ' ' || started_at FROM job_runs ORDER BY job_run_id DESC LIMIT 1});
    ($info{db_version}) = $dbh->selectrow_array(q{SELECT sqlite_version()});
    return \%info;
}

sub job_log {
    my ($dbh, $user, $limit) = @_;
    PIMS::Security::authorize($user, 'job.run');
    return $dbh->selectall_arrayref(
        q{SELECT job_run_id, job_name, started_at, finished_at, status, detail FROM job_runs
          ORDER BY job_run_id DESC LIMIT ?}, { Slice => {} }, int($limit));
}

1;
