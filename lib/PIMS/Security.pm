package PIMS::Security;
# Password hashing (PBKDF2-HMAC-SHA256 built on Digest::SHA), sessions, lockout and role checks.
# Passwords are never stored or logged; only a per-user salt and derived hash are persisted.
use strict;
use warnings;
use Digest::SHA qw(hmac_sha256 sha256_hex);
use MIME::Base64 qw(encode_base64);
use PIMS::DB;

our $ITERATIONS = 4000;   # demo cost; documented as non-production

# Role -> permitted action set. Enforced in every service call (trusted boundary).
my %PERMS = (
    ADMIN      => { map { $_ => 1 } qw(customer.write policy.write policy.bind claim.write claim.pay
                                        billing.write billing.pay report.read admin.write audit.read job.run) },
    UNDERWRITER=> { map { $_ => 1 } qw(customer.write policy.write policy.bind report.read) },
    CLAIMS     => { map { $_ => 1 } qw(customer.write claim.write claim.pay report.read) },
    BILLING    => { map { $_ => 1 } qw(billing.write billing.pay report.read) },
    VIEWER     => { map { $_ => 1 } qw(report.read) },
);

sub pbkdf2 {
    my ($password, $salt, $iter) = @_;
    my $block = hmac_sha256($salt . pack('N', 1), $password);
    my $u = $block;
    for (2 .. $iter) {
        $u = hmac_sha256($u, $password);
        $block ^= $u;
    }
    return unpack('H*', $block);
}

sub new_salt {
    my $seed = join '', time, $$, rand(), __PACKAGE__;
    my $salt = sha256_hex($seed);
    return substr($salt, 0, 32);
}

sub hash_password {
    my ($password, $salt) = @_;
    $salt = new_salt() unless defined $salt;
    return ($salt, pbkdf2($password, $salt, $ITERATIONS));
}

sub verify_password {
    my ($password, $salt, $expected_hash) = @_;
    my $calc = pbkdf2($password, $salt, $ITERATIONS);
    return _const_eq($calc, $expected_hash);
}

# Constant-time string comparison.
sub _const_eq {
    my ($a, $b) = @_;
    return 0 unless length($a) == length($b);
    my $diff = 0;
    $diff |= ord(substr($a, $_, 1)) ^ ord(substr($b, $_, 1)) for 0 .. length($a) - 1;
    return $diff == 0;
}

sub role_allows {
    my ($role, $action) = @_;
    return 0 unless defined $role && exists $PERMS{$role};
    return $PERMS{$role}{$action} ? 1 : 0;
}

sub authorize {
    my ($user, $action) = @_;
    die "Not signed in\n" unless $user;
    die "Access denied for action '$action'\n" unless role_allows($user->{role}, $action);
    return 1;
}

# Authenticates a user. Tracks failed logins and enforces lockout.
sub login {
    my ($dbh, $cfg, $username, $password) = @_;
    my $row = $dbh->selectrow_hashref(
        q{SELECT user_id, username, full_name, role, password_salt, password_hash,
                 active, failed_logins, locked_until, must_change_password
          FROM users WHERE username = ?}, undef, $username);
    return _attempt($dbh, $username, 'UNKNOWN_USER', { ok => 0, reason => 'Invalid username or password' }) unless $row;
    return _attempt($dbh, $username, 'DISABLED', { ok => 0, reason => 'Account is disabled' }) unless $row->{active};

    my $now = _now();
    if ($row->{locked_until} && $row->{locked_until} gt $now) {
        return _attempt($dbh, $username, 'LOCKED', { ok => 0, reason => 'Account is locked. Try again later.' });
    }

    if (verify_password($password, $row->{password_salt}, $row->{password_hash})) {
        $dbh->do(q{UPDATE users SET failed_logins = 0, locked_until = NULL WHERE user_id = ?},
                 undef, $row->{user_id});
        my $session = create_session($dbh, $cfg, $row->{user_id});
        return _attempt($dbh, $username, 'OK',
            { ok => 1, session => $session, user => $row, must_change_password => $row->{must_change_password} ? 1 : 0 });
    }

    my $fails = $row->{failed_logins} + 1;
    my $max = $cfg->get('max_failed_logins');
    my $locked;
    if ($fails >= $max) {
        $locked = _plus_minutes($cfg->get('lockout_minutes'));
        $fails = 0;
    }
    $dbh->do(q{UPDATE users SET failed_logins = ?, locked_until = ? WHERE user_id = ?},
             undef, $fails, $locked, $row->{user_id});
    return _attempt($dbh, $username, 'BAD_PASSWORD', { ok => 0, reason => 'Invalid username or password' });
}

# Writes one login_log row (username and outcome only, never the password) and returns the result.
sub _attempt {
    my ($dbh, $username, $outcome, $result) = @_;
    $dbh->do(q{INSERT INTO login_log (username, outcome, logged_at) VALUES (?,?,?)},
             undef, substr($username // '', 0, 64), $outcome, _now());
    return $result;
}

sub create_session {
    my ($dbh, $cfg, $user_id) = @_;
    my $sid = substr(sha256_hex(join '', time, $$, rand(), $user_id), 0, 40);
    my $csrf = substr(sha256_hex(join '', 'csrf', time, $$, rand(), $sid), 0, 40);
    my $expires = _plus_minutes($cfg->get('session_minutes'));
    $dbh->do(q{INSERT INTO sessions (session_id, user_id, created_at, expires_at, csrf_token) VALUES (?,?,?,?,?)},
             undef, $sid, $user_id, _now(), $expires, $csrf);
    return $sid;
}

# The CSRF token for a session; a form POST must echo it back.
sub csrf_token_for {
    my ($dbh, $session_id) = @_;
    return undef unless defined $session_id;
    return $dbh->selectrow_array(q{SELECT csrf_token FROM sessions WHERE session_id = ?}, undef, $session_id);
}

sub csrf_ok {
    my ($dbh, $session_id, $submitted) = @_;
    my $expected = csrf_token_for($dbh, $session_id);
    return 0 unless defined $expected && length $expected && defined $submitted;
    return _const_eq($expected, $submitted) ? 1 : 0;
}

# Returns the signed-in user for a valid, unexpired session; otherwise undef.
sub current_user {
    my ($dbh, $session_id) = @_;
    return undef unless defined $session_id && length $session_id;
    my $row = $dbh->selectrow_hashref(
        q{SELECT u.user_id, u.username, u.full_name, u.role, u.must_change_password, s.expires_at, u.active
          FROM sessions s JOIN users u ON u.user_id = s.user_id
          WHERE s.session_id = ?}, undef, $session_id);
    return undef unless $row;
    if ($row->{expires_at} le _now()) {
        $dbh->do(q{DELETE FROM sessions WHERE session_id = ?}, undef, $session_id);
        return undef;
    }
    return undef unless $row->{active};
    $row->{must_change_password_flag} = $row->{must_change_password} ? 1 : 0;
    return $row;
}

sub logout {
    my ($dbh, $session_id) = @_;
    $dbh->do(q{DELETE FROM sessions WHERE session_id = ?}, undef, $session_id) if $session_id;
    return 1;
}

sub _now {
    my @t = gmtime();
    return sprintf('%04d-%02d-%02d %02d:%02d:%02d', $t[5] + 1900, $t[4] + 1, $t[3], $t[2], $t[1], $t[0]);
}

sub _plus_minutes {
    my ($m) = @_;
    my @t = gmtime(time + $m * 60);
    return sprintf('%04d-%02d-%02d %02d:%02d:%02d', $t[5] + 1900, $t[4] + 1, $t[3], $t[2], $t[1], $t[0]);
}

1;
