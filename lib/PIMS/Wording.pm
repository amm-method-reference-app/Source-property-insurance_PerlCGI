package PIMS::Wording;
# Policy wording register. Standard policy wordings are versioned documents with an effective date.
# A policy is issued on the wording in force on its start date, so the register must answer "which
# version applied on this date". A new version never edits an old one: it is added with a later
# effective date, and the earlier version remains for policies already in force.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Validate qw(required_text iso_date bounded_int);
use PIMS::Audit;
use PIMS::DB;

our @PRODUCTS = qw(HOME_BUILDINGS HOME_CONTENTS COMMERCIAL_PROPERTY);

# Adds a wording version. Versions of one product must have strictly increasing effective dates,
# so there is never an ambiguous "in force" answer.
sub add_version {
    my ($dbh, $user, $product, $version, $effective_on, $title) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    die "Unknown product '$product'\n" unless grep { $_ eq ($product // '') } @PRODUCTS;
    my $v = bounded_int('Version', $version, 1, 999);
    my $eff = iso_date('Effective date', $effective_on);
    my $t = required_text('Wording title', $title, 120);
    my ($latest_eff, $latest_v) = $dbh->selectrow_array(
        q{SELECT effective_on, version FROM wordings WHERE product = ? ORDER BY effective_on DESC LIMIT 1},
        undef, $product);
    die "Effective date must be after the latest version ($latest_eff)\n"
        if defined $latest_eff && $eff le $latest_eff;
    die "Version must be higher than the latest ($latest_v)\n"
        if defined $latest_v && $v <= $latest_v;
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO wordings (product, version, effective_on, title) VALUES (?,?,?,?)},
                 undef, $product, $v, $eff, $t);
        my $id = $dbh->last_insert_id(undef, undef, 'wordings', 'wording_id');
        PIMS::Audit::record($dbh, $user->{user_id}, 'wording.add', 'wording', $id);
        return $id;
    });
}

# The wording in force for a product on a date: the latest version effective on or before it.
sub in_force {
    my ($dbh, $user, $product, $on) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $date = iso_date('Date', $on);
    my $w = $dbh->selectrow_hashref(
        q{SELECT wording_id, product, version, effective_on, title FROM wordings
          WHERE product = ? AND effective_on <= ? ORDER BY effective_on DESC LIMIT 1},
        undef, $product, $date);
    return $w;
}

# The wording a policy was issued on, from its start date.
sub for_policy {
    my ($dbh, $user, $policy_id, $product) = @_;
    my ($start) = $dbh->selectrow_array(q{SELECT start_date FROM policies WHERE policy_id = ?}, undef, $policy_id);
    die "Policy not found\n" unless defined $start;
    return in_force($dbh, $user, $product, $start);
}

# Full history of one product, oldest first.
sub history {
    my ($dbh, $user, $product) = @_;
    PIMS::Security::authorize($user, 'report.read');
    die "Unknown product '$product'\n" unless grep { $_ eq ($product // '') } @PRODUCTS;
    return $dbh->selectall_arrayref(
        q{SELECT version, effective_on, title FROM wordings WHERE product = ? ORDER BY effective_on},
        { Slice => {} }, $product);
}

1;
