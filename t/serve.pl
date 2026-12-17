#!/usr/bin/perl
# Minimal loopback HTTP server for testing. Binds to 127.0.0.1 only and runs web/pims.cgi per request
# using the CGI/1.1 environment variables. Not for production use: it handles one request at a time.
# Usage: perl t/serve.pl --port 8080 [--db path/to/demo.db]
use strict;
use warnings;
use FindBin qw($Bin);
use HTTP::Daemon;
use HTTP::Status;
use IPC::Open3;
use Symbol qw(gensym);

my ($port, $db) = (8080, undef);
while (@ARGV) {
    my $a = shift @ARGV;
    if    ($a eq '--port') { $port = shift @ARGV }
    elsif ($a eq '--db')   { $db = shift @ARGV }
    else { die "Unknown argument: $a\n" }
}

my $d = HTTP::Daemon->new(LocalAddr => '127.0.0.1', LocalPort => $port, ReuseAddr => 1)
    or die "Cannot listen on 127.0.0.1:$port: $!\n";
$ENV{PIMS_DB_PATH} = $db if defined $db;
local $SIG{TERM} = sub { exit 0 };

print "Listening on http://127.0.0.1:$port\n";
while (my $c = $d->accept) {
    while (my $r = $c->get_request) {
        my $uri = $r->uri;
        if ($uri->path eq '/') {
            $c->send_response(HTTP::Response->new(200, 'OK', undef, "ok"));
            next;
        }
        if ($uri->path !~ m{/pims\.cgi$}) {
            $c->send_error(RC_NOT_FOUND);
            next;
        }
        my $out = run_cgi($r, $uri);
        $c->send_response(build_response($out));
    }
    $c->close;
}

sub run_cgi {
    my ($r, $uri) = @_;
    my %env = (
        REQUEST_METHOD => $r->method,
        QUERY_STRING   => ($uri->query // ''),
        CONTENT_LENGTH => length($r->content // ''),   # byte length of the request body
        CONTENT_TYPE   => ($r->header('Content-Type') // ''),
        HTTP_COOKIE    => ($r->header('Cookie') // ''),
        SERVER_NAME    => '127.0.0.1',
        SERVER_PORT    => $port,
        SCRIPT_NAME    => '/pims.cgi',
        PATH_INFO      => '',
        GATEWAY_INTERFACE => 'CGI/1.1',
        REMOTE_ADDR    => '127.0.0.1',
    );
    local @ENV{keys %env} = values %env;
    local $ENV{PIMS_DB_PATH} = $ENV{PIMS_DB_PATH};

    my $body = $r->content // '';
    my $err = gensym;
    my $pid = open3(my $in, my $out, $err, $^X, "$Bin/../web/pims.cgi");
    binmode $in; binmode $out; binmode $err;
    print $in $body;
    close $in;
    local $/;
    my $raw = <$out>;
    my $errors = <$err>;
    waitpid($pid, 0);
    print STDERR $errors if defined $errors && length $errors;
    return $raw // '';
}

sub build_response {
    my ($raw) = @_;
    my ($head, $body) = split /\r?\n\r?\n/, $raw, 2;
    my $res = HTTP::Response->new(200, 'OK');
    my $status = 200;
    for my $line (split /\r?\n/, $head // '') {
        my ($k, $v) = split /:\s*/, $line, 2;
        next unless defined $v;
        if (lc $k eq 'status') { ($status) = $v =~ /^(\d+)/; next }
        $res->header($k => $v);
    }
    $res->code($status);
    $res->message(HTTP::Status::status_message($status) // 'OK');
    $res->content($body // '');
    return $res;
}
