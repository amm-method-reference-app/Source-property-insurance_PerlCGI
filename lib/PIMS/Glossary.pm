package PIMS::Glossary;
# Global search across the main record types, and a read-only view of the running configuration.
# Search returns at most $limit hits per type, so one broad term cannot flood the page.
use strict;
use warnings;
use PIMS::Security;
use PIMS::DB;

my @CONFIG_KEYS = qw(db_path db_marker session_minutes max_failed_logins lockout_minutes search_limit
                     referral_premium_cents payment_approval_cents grace_days host port);

sub search_all {
    my ($dbh, $user, $term, $limit) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $t = defined $term ? $term : '';
    $t =~ s/^\s+|\s+$//g;
    die "Enter at least 2 characters to search\n" if length($t) < 2;
    die "Search text is at most 60 characters\n" if length($t) > 60;
    my $lim = int($limit // 10);
    die "Limit must be between 1 and 50\n" if $lim < 1 || $lim > 50;
    my $like = '%' . $t . '%';
    my %hits;
    $hits{customers} = $dbh->selectall_arrayref(
        q{SELECT customer_id AS id, last_name || ', ' || first_name AS label FROM customers
          WHERE last_name LIKE ? OR first_name LIKE ? OR email LIKE ? ORDER BY last_name LIMIT ?},
        { Slice => {} }, $like, $like, $like, $lim);
    $hits{policies} = $dbh->selectall_arrayref(
        q{SELECT policy_id AS id, policy_no AS label FROM policies WHERE policy_no LIKE ? ORDER BY policy_no LIMIT ?},
        { Slice => {} }, $like, $lim);
    $hits{claims} = $dbh->selectall_arrayref(
        q{SELECT claim_id AS id, claim_no AS label FROM claims WHERE claim_no LIKE ? ORDER BY claim_no LIMIT ?},
        { Slice => {} }, $like, $lim);
    $hits{complaints} = $dbh->selectall_arrayref(
        q{SELECT complaint_id AS id, summary AS label FROM complaints WHERE summary LIKE ? ORDER BY complaint_id LIMIT ?},
        { Slice => {} }, $like, $lim);
    return \%hits;
}

# The configuration keys the screen shows, with secrets excluded. The db_path is shown as a file name only.
sub config_view {
    my ($cfg, $user) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    my %view;
    for my $k (@CONFIG_KEYS) {
        my $v = $cfg->get($k);
        $v = (defined $v ? $v : '') =~ s{^.*[/\\]}{}r if $k eq 'db_path';
        $view{$k} = defined $v ? $v : '';
    }
    return \%view;
}

1;
