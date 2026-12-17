package PIMS::Config;
# Reads key=value configuration. Values may be overridden by PIMS_* environment variables.
use strict;
use warnings;
use Cwd ();
use File::Basename qw(dirname);
use File::Spec;

my %DEFAULTS = (
    db_path          => 'data/pims_demo.db',
    db_marker        => 'PIMS-DEMO-DATABASE',
    session_minutes  => 30,
    max_failed_logins=> 5,
    lockout_minutes  => 15,
    search_limit     => 50,
    referral_premium_cents => 500000,   # quotes above this premium are referred
    bind_min_premium_cents => 1,
    payment_approval_cents => 1000000,  # payments above this need an ADMIN
    cat_area_limit_cents   => 2000000000000, # sum insured per postcode area before an accumulation alert
    premium_tax_bp        => 1200,           # insurance premium tax, 12.00% (synthetic rate for the demo)
    holidays              => '',             # comma-separated ISO dates treated as non-working days
    host             => '127.0.0.1',
    port             => 8080,
);

sub load {
    my ($class, $file) = @_;
    my %cfg = %DEFAULTS;
    if (defined $file && -f $file) {
        open(my $fh, '<', $file) or die "Cannot read config $file: $!\n";
        while (my $line = <$fh>) {
            chomp $line;
            $line =~ s/\r$//;
            next if $line =~ /^\s*(#|$)/;
            if ($line =~ /^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$/) {
                $cfg{$1} = $2;
            }
        }
        close $fh;
    }
    for my $k (keys %DEFAULTS) {
        my $env = 'PIMS_' . uc($k);
        $cfg{$k} = $ENV{$env} if defined $ENV{$env} && length $ENV{$env};
    }
    # Relative paths are resolved against the project folder, not the web server's working directory.
    if ($cfg{db_path} !~ m{^(?:/|[A-Za-z]:)}) {
        my $root = Cwd::abs_path(File::Spec->catdir(dirname(__FILE__), '..', '..'));
        $cfg{db_path} = File::Spec->catfile($root, split m{/}, $cfg{db_path});
    }
    return bless { %cfg }, $class;
}

sub get {
    my ($self, $key) = @_;
    return $self->{$key};
}

1;
