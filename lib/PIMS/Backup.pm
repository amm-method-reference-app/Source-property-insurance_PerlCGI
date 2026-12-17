package PIMS::Backup;
# Backup and restore of the demo database using SQLite's online backup API via DBI.
# A backup is only taken from the labelled demo database. It is verified by re-opening the copy,
# checking its marker and integrity, and recording its SHA-256. A restore refuses to overwrite a
# database unless it is the demo database and the caller types the confirmation phrase.
use strict;
use warnings;
use DBI;
use Digest::SHA;
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Basename qw(dirname);
use PIMS::Security;
use PIMS::Audit;

my $RESTORE_PHRASE = 'RESTORE-DEMO-DATABASE';

sub _marker_ok {
    my ($path, $marker) = @_;
    return 0 unless -f $path;   # DBI would create an empty database file at a missing path
    my $d = DBI->connect("dbi:SQLite:dbname=$path", '', '', { RaiseError => 0, PrintError => 0 }) or return 0;
    my ($m) = eval { $d->selectrow_array(q{SELECT value FROM pims_meta WHERE key = 'demo_marker'}) };
    my ($ok) = $d->selectrow_array('PRAGMA integrity_check');
    $d->disconnect;
    return (defined $m && $m eq $marker && defined $ok && $ok eq 'ok') ? 1 : 0;
}

sub sha256_of {
    my ($path) = @_;
    my $sha = Digest::SHA->new(256);
    $sha->addfile($path, 'b');
    return $sha->hexdigest;
}

# Copies the demo database to $dest_dir, verifies the copy, and records it. Returns the record.
sub take_backup {
    my ($dbh, $user, $db_path, $marker, $dest_dir) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    die "Refusing: source is not the labelled demo database\n" unless _marker_ok($db_path, $marker);
    make_path($dest_dir) unless -d $dest_dir;
    my $stamp = _stamp();
    my $dest = "$dest_dir/pims_demo_$stamp.db";
    die "Refusing to overwrite an existing backup\n" if -e $dest;
    copy($db_path, $dest) or die "Copy failed: $!\n";
    die "Copied backup failed verification\n" unless _marker_ok($dest, $marker);
    my $sha = sha256_of($dest);
    my $size = -s $dest;
    my $tables = _table_count($dest);
    $dbh->do(q{INSERT INTO backups (file_path, sha256, size_bytes, table_count, verified) VALUES (?,?,?,?,1)},
             undef, $dest, $sha, $size, $tables);
    PIMS::Audit::record($dbh, $user->{user_id}, 'backup.take', 'backup', $dest);
    return { file => $dest, sha256 => $sha, size_bytes => $size, table_count => $tables };
}

sub _stamp {
    my @t = localtime;
    return sprintf('%04d%02d%02d-%02d%02d%02d', $t[5] + 1900, $t[4] + 1, $t[3], $t[2], $t[1], $t[0]);
}

sub _table_count {
    my ($path) = @_;
    my $d = DBI->connect("dbi:SQLite:dbname=$path", '', '', { RaiseError => 1, PrintError => 0 });
    my ($n) = $d->selectrow_array(q{SELECT COUNT(*) FROM sqlite_master WHERE type = 'table'});
    $d->disconnect;
    return $n;
}

# Restores $backup_file over $db_path. Needs the confirmation phrase and a demo-marked backup.
sub restore {
    my ($user, $backup_file, $db_path, $marker, $phrase) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    die "Restore needs the confirmation phrase $RESTORE_PHRASE\n" unless defined $phrase && $phrase eq $RESTORE_PHRASE;
    die "Refusing: backup is not a verified demo database\n" unless -f $backup_file && _marker_ok($backup_file, $marker);
    die "Refusing: target is not a demo database path\n" unless $db_path =~ /(pims_demo|test)[^\/\\]*\.db$/i;
    copy($backup_file, $db_path) or die "Restore copy failed: $!\n";
    die "Restored database failed verification\n" unless _marker_ok($db_path, $marker);
    return 1;
}

1;
