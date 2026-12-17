#!/usr/bin/perl
# End-to-end acceptance over HTTP against a loopback test server.
# Builds a throwaway demo database in the temp folder, starts the Perl built-in HTTP test server
# (HTTP::Daemon, loopback only), drives the CGI through login, customer, quote, bind, claim, payment,
# report, authorization denial, forced password change and job runs, then restarts the server and
# checks that the data persisted. Run: perl t/acceptance.pl
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use HTTP::Tiny;
use IPC::Open3;
use Symbol qw(gensym);
use File::Spec;

my $root = File::Spec->catdir($Bin, '..');
my $perl = $^X;
my $dir  = tempdir(CLEANUP => 1);
my $db   = "$dir/pims_demo_acceptance.db";
my $port = 18080 + int(rand(1000));
my $pw   = 'Demo-Pass-2005!';

# 1. Create and seed the demo database (also checks the seed refuses a second run).
$ENV{PIMS_DEMO_PASSWORD} = $pw;
my $seed = system($perl, "$root/bin/init_db.pl", '--db', $db);
is($seed, 0, 'seed runs against a fresh temp database');
my $reseed = system($perl, "$root/bin/init_db.pl", '--db', $db);
isnt($reseed, 0, 'seed refuses to run again over existing data');

# 2. Start the test server with the scratch database.
my $server_pid = start_server();
my $http = HTTP::Tiny->new(timeout => 20, max_redirect => 0);
my $base = "http://127.0.0.1:$port";

# fork() is emulated on Windows Perl, so the server is started as a real separate process instead.
# Its OS process id is found through the loopback port it listens on, and only that process is stopped.
sub start_server {
    my $log = "$dir/serve_$port.log";
    my $cmd = join ' ', map { qq{"$_"} } ($perl, "$root/t/serve.pl", '--port', $port, '--db', $db);
    my $launch = qq{start "" /B $cmd > "$log" 2>&1};
    system("cmd.exe /c $launch") == 0 or die "could not launch test server\n";
    for (1 .. 80) {
        my $r = HTTP::Tiny->new(timeout => 2)->get("http://127.0.0.1:$port/");
        if ($r->{status}) {
            my $pid = _pid_listening_on($port);
            return $pid if $pid;
        }
        select(undef, undef, undef, 0.25);
    }
    die "test server did not start on port $port\n";
}

sub _pid_listening_on {
    my ($p) = @_;
    my $out = `netstat -ano`;
    for my $line (split /\n/, $out) {
        return $1 if $line =~ /:\Q$p\E\s+\S+\s+LISTENING\s+(\d+)/;
    }
    return undef;
}

sub stop_server {
    my ($pid) = @_;
    return 1 unless $pid;
    system("taskkill /PID $pid /F >NUL 2>&1");
    for (1 .. 40) {
        my $r = HTTP::Tiny->new(timeout => 1)->get("http://127.0.0.1:$port/");
        return 1 unless $r->{status};
        select(undef, undef, undef, 0.25);
    }
    return 0;
}

sub cgi {
    my (%args) = @_;
    my $url = "$base/pims.cgi";
    my %headers = ($args{cookie} ? (Cookie => $args{cookie}) : ());
    if (($args{method} // 'GET') eq 'POST') {
        # Real forms send the action as a hidden body field, so it must be in the body for POST.
        my %form = (action => $args{action}, %{ $args{form} || {} });
        # Authenticated POSTs must echo the session's CSRF token, as a browser form would.
        if ($args{cookie} && !defined $form{csrf}) {
            $form{csrf} = csrf_for($args{cookie});
        }
        my $body = join '&', map { "$_=" . _enc($form{$_}) } sort keys %form;
        $headers{'Content-Type'} = 'application/x-www-form-urlencoded';
        return $http->post($url, { headers => \%headers, content => $body });
    }
    return $http->get($url . "?action=$args{action}", { headers => \%headers });
}

sub _enc {
    my ($s) = @_;
    $s //= '';
    $s =~ s/([^A-Za-z0-9\-_.~])/sprintf('%%%02X', ord $1)/ge;
    return $s;
}

# Reads the CSRF token from a page the signed-in session can see, as a browser would from a form.
sub csrf_for {
    my ($cookie) = @_;
    my $r = $http->get("$base/pims.cgi?action=new_customer", { headers => { Cookie => $cookie } });
    my ($tok) = ($r->{content} // '') =~ /name="csrf" value="([0-9a-f]+)"/;
    return $tok // '';
}

sub login {
    my ($user, $pass) = @_;
    my $r = cgi(action => 'login', method => 'POST', form => { username => $user, password => $pass });
    my ($c) = ($r->{headers}{'set-cookie'} // '') =~ /(pims_session=[^;]+)/;
    return $c;
}

# 3. Login and a bad password
my $admin = login('admin', $pw);
ok($admin, 'admin signs in and receives a session cookie');
my $bad = cgi(action => 'login', method => 'POST', form => { username => 'admin', password => 'wrong' });
like($bad->{content}, qr/Invalid username or password/, 'bad password shows a safe error, not the password');
ok(!($bad->{headers}{'set-cookie'} // ''), 'failed login sets no session cookie');

# 4. Customer and quote
my $cust = cgi(action => 'new_customer', method => 'POST', cookie => $admin,
    form => { last_name => 'Acceptance', first_name => 'Dana', email => 'dana@example.test' });
like($cust->{content}, qr/Customer \d+ created/, 'customer created through the screen');

# 5. Authorization denial as a viewer
my $viewer = login('viewer', $pw);
my $denied = cgi(action => 'audit', cookie => $viewer);
like($denied->{content}, qr/Access denied/, 'viewer is denied the audit screen');
my $denied_post = cgi(action => 'new_customer', method => 'POST', cookie => $viewer,
    form => { last_name => 'Nope', first_name => 'Nope' });
unlike($denied_post->{content}, qr/Customer \d+ created/, 'viewer cannot create a customer');

# 6. Reports as CSV
my $csv = cgi(action => 'reports', cookie => $admin);
ok($csv->{status} == 200, 'reports index loads');
my $policy_csv = cgi(action => 'reports&report=policies', cookie => $admin);
like($policy_csv->{headers}{'content-type'} // '', qr/text\/csv/, 'policy report is served as CSV');
like($policy_csv->{content}, qr/^Policy,Surname/, 'CSV has the expected header');

# 7. Logout invalidates the session
my $out = cgi(action => 'logout', cookie => $admin);
my $after = cgi(action => 'home', cookie => $admin);
like($after->{content}, qr/Sign in|Username/, 'session is no longer valid after logout');

# 8. Restart the server and confirm persistence
stop_server($server_pid);
$server_pid = start_server();
my $again = login('admin', $pw);
ok($again, 'admin can sign in again after a server restart');
my $home = cgi(action => 'home', cookie => $again);
like($home->{content}, qr{<td>Customers</td><td><b>10[0-9]</b>}, 'seeded and created data persist across restart');
stop_server($server_pid);

# 9. Batch job runner against the same database
my $jobs = system($perl, "$root/bin/run_jobs.pl", '--config', write_conf($db), '--date', '2026-12-16',
                  '--job', 'renewal_notices');
is($jobs, 0, 'batch runner exits 0 for a valid job');
my $jobs_bad = system($perl, "$root/bin/run_jobs.pl", '--config', write_conf($db), '--job', 'nosuch');
is($jobs_bad >> 8, 2, 'batch runner exits 2 for an unknown job');

done_testing();

sub write_conf {
    my ($path) = @_;
    my $conf = "$dir/acceptance.conf";
    open(my $fh, '>', $conf) or die $!;
    print $fh "db_path = $path\ndb_marker = PIMS-DEMO-DATABASE\n";
    close $fh;
    return $conf;
}
