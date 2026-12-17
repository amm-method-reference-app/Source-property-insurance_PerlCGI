package PIMS::Ratings;
# Rating-factor administration. Factors drive PIMS::Policy::calculate_premium, so changes are
# ADMIN-only, validated, and audited. A factor row is unique by (type, key, minimum value).
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Validate qw(bounded_int in_list required_text);
use PIMS::DB;

my @TYPES = qw(BASE_RATE_BP CONSTRUCTION_PCT AGE_PCT);

# Which keys are legal for each factor type.
my %KEYS = (
    BASE_RATE_BP     => sub { $_[0] eq '' },
    CONSTRUCTION_PCT => sub { $_[0] =~ /^(MASONRY|FRAME|STEEL)$/ },
    AGE_PCT          => sub { $_[0] eq 'age' },
);

# Allowed value ranges, in basis points or percent.
my %RANGE = (
    BASE_RATE_BP     => [1, 500],
    CONSTRUCTION_PCT => [50, 300],
    AGE_PCT          => [50, 300],
);

sub list_factors {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(
        q{SELECT factor_type, factor_key, min_value, max_value, value FROM rating_factors
          ORDER BY factor_type, factor_key, min_value}, { Slice => {} });
}

sub set_factor {
    my ($dbh, $user, %a) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    my $type = in_list('Factor type', $a{type}, @TYPES);
    my $key = defined $a{key} ? $a{key} : '';
    die "Factor key is not valid for $type\n" unless $KEYS{$type}->($key);
    my $min = bounded_int('Minimum value', $a{min_value} // 0, 0, 1000);
    my $value = bounded_int('Factor value', $a{value}, $RANGE{$type}[0], $RANGE{$type}[1]);
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO rating_factors (factor_type, factor_key, min_value, value) VALUES (?,?,?,?)
                   ON CONFLICT (factor_type, factor_key, min_value) DO UPDATE SET value = excluded.value},
                 undef, $type, $key, $min, $value);
        PIMS::Audit::record($dbh, $user->{user_id}, 'rating.set', 'rating_factor', "$type/$key/$min");
        return $value;
    });
}

sub remove_factor {
    my ($dbh, $user, %a) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    my $type = in_list('Factor type', $a{type}, @TYPES);
    my $key = defined $a{key} ? $a{key} : '';
    my $min = bounded_int('Minimum value', $a{min_value} // 0, 0, 1000);
    my $base_count = $dbh->selectrow_array(
        q{SELECT COUNT(*) FROM rating_factors WHERE factor_type = ?}, undef, $type);
    die "The last $type factor cannot be removed\n" if $base_count <= 1;
    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->do(q{DELETE FROM rating_factors WHERE factor_type = ? AND factor_key = ? AND min_value = ?},
                            undef, $type, $key, $min);
        die "Factor not found\n" unless $rows == 1;
        PIMS::Audit::record($dbh, $user->{user_id}, 'rating.remove', 'rating_factor', "$type/$key/$min");
        return 1;
    });
}

# Lookup (drop-down) values used by forms.
sub set_lookup {
    my ($dbh, $user, $category, $code, $label) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    die "Category must be lower case letters or underscores\n" unless defined $category && $category =~ /^[a-z_]{2,32}$/;
    die "Code must be upper case letters, digits or underscores\n" unless defined $code && $code =~ /^[A-Z][A-Z0-9_]{0,31}$/;
    my $text = required_text('Lookup label', $label, 80);
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO lookups (category, code, label) VALUES (?,?,?)
                   ON CONFLICT (category, code) DO UPDATE SET label = excluded.label},
                 undef, $category, $code, $text);
        PIMS::Audit::record($dbh, $user->{user_id}, 'lookup.set', 'lookup', "$category/$code");
        return $code;
    });
}

sub lookups_in {
    my ($dbh, $user, $category) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(q{SELECT code, label FROM lookups WHERE category = ? ORDER BY code},
                                    { Slice => {} }, $category);
}

1;
