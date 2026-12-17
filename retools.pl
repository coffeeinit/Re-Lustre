#!/usr/bin/perl
use v5.44;
use Cwd qw(abs_path);
use File::Basename qw(basename dirname);
use File::Find qw(find);
use File::Spec;
use POSIX qw(_exit);

our $VERSION = '1.0';

use constant {
    LUSTRE_MAGIC     => 0x0BD00BD0,    # LL_SUPER_MAGIC
    GB_BYTES         => 1_000_000_000,
    MAX_STRIPE_COUNT => 160,
};

my $self_path = abs_path($0) // $0;
my $invoked   = basename($0);

# Determine target tool either from symlink name or first argument
my %tool_aliases = (
    bzip2    => 'bzip2',
    mbzip2   => 'bzip2',
    bunzip2  => 'bunzip2',
    mbunzip2 => 'bunzip2',
    bzcat    => 'bzcat',
    mbzcat   => 'bzcat',
    gzip     => 'gzip',
    mgzip    => 'gzip',
    gunzip   => 'gunzip',
    mgunzip  => 'gunzip',
    zcat     => 'zcat',
    gzcat    => 'zcat',
    mgzcat   => 'zcat',
    rsync    => 'rsync',
    mrsync   => 'rsync',
    tar      => 'tar',
    mtar     => 'tar',
);

my $tool;
if (exists $tool_aliases{$invoked}) {
    $tool = $tool_aliases{$invoked};
} else {
    my $first = shift @ARGV;
    if (!defined $first || $first eq '-h' || $first eq '--help') {
        print usage();
        exit(defined $first ? 0 : 1);
    }
    $tool = $tool_aliases{$first} // die "Unsupported tool '$first'.\n\n" . usage();
}

my $real_bin = find_real_binary($tool)
    // die "ERROR: Unable to locate system '$tool' binary in PATH.\n";

my $has_lfs = defined find_real_binary('lfs');
if (!$has_lfs) {
    exec($real_bin, @ARGV) or die "exec $real_bin: $!\n";
}

if ($tool eq 'bzip2' || $tool eq 'bunzip2' || $tool eq 'gzip' || $tool eq 'gunzip') {
    exit handle_compressor($tool, $real_bin, @ARGV);
} elsif ($tool eq 'tar') {
    exit handle_tar($real_bin, @ARGV);
} elsif ($tool eq 'rsync') {
    exit handle_rsync($real_bin, @ARGV);
} else {
    exec($real_bin, @ARGV) or die "exec $real_bin: $!\n";
}

###############
### helpers ###
###############

sub find_real_binary ($name) {
    foreach my $dir (split(/:/, $ENV{PATH} // '/usr/bin:/bin')) {
        next unless length $dir;
        my $cand = File::Spec->catfile($dir, $name);
        next unless -x $cand && !-d $cand;
        my $resolved = abs_path($cand);
        next if defined $resolved && $resolved eq $self_path;
        return $cand;
    }
    return undef;
}

sub is_lustre_path ($path) {
    my $dir = -d $path ? $path : dirname($path);
    $dir = '.' unless defined $dir && length $dir;
    return 0 unless -d $dir;

    open(my $fh, '-|', 'stat', '-f', '-c', '%t', $dir) or return 0;
    my $hex = <$fh>;
    close $fh;
    return 0 if $? != 0 || !defined $hex;
    chomp $hex;
    return 0 unless $hex =~ /^[0-9a-fA-F]+$/;
    return hex($hex) == LUSTRE_MAGIC;
}

sub calc_stripe_count ($bytes) {
    return 1 if !defined $bytes || $bytes <= 0;
    my $count = int($bytes / GB_BYTES) + 1;
    return $count > MAX_STRIPE_COUNT ? MAX_STRIPE_COUNT : $count;
}

sub precreate_striped ($path, $scount) {
    return 0 if $scount <= 1 || -e $path || !is_lustre_path(dirname($path));
    my $rc = system('lfs', 'setstripe', '-c', $scount, $path);
    if ($rc != 0) {
        unlink $path if -e $path && -z $path;
        return 0;
    }
    return 1;
}

sub run_with_stdout_file ($out_path, @cmd) {
    open(my $out_fh, '>', $out_path) or return 0;
    my $pid = fork();
    if (!defined $pid) {
        close $out_fh;
        return 0;
    }
    if ($pid == 0) {
        open(STDOUT, '>&', $out_fh) or _exit(127);
        close $out_fh;
        exec(@cmd) or _exit(127);
    }
    close $out_fh;
    waitpid($pid, 0);
    return ($? == 0) ? 1 : 0;
}

###########################
### gzip / bzip2 engine ###
###########################

sub handle_compressor ($tool, $real_bin, @args) {
    my $is_bzip2 = ($tool eq 'bzip2' || $tool eq 'bunzip2');
    my $decompress = ($tool eq 'bunzip2' || $tool eq 'gunzip') ? 1 : 0;
    my $suffix = $is_bzip2 ? '.bz2' : '.gz';
    my ($to_stdout, $keep, $force, $passthrough) = (0, 0, 0, 0);

    my (@flags, @files);
    my $end_opts = 0;
    for (my $i = 0; $i < @args; $i++) {
        my $arg = $args[$i];
        if ($end_opts) {
            push @files, $arg;
            next;
        }
        if ($arg eq '--') {
            $end_opts = 1;
            next;
        }
        if ($arg =~ /^-/) {
            if ($arg eq '-c' || $arg eq '--stdout' || $arg eq '--to-stdout') {
                $to_stdout = 1;
            } elsif ($arg eq '-d' || $arg eq '--decompress' || $arg eq '--uncompress') {
                $decompress = 1;
            } elsif ($arg eq '-k' || $arg eq '--keep') {
                $keep = 1;
            } elsif ($arg eq '-f' || $arg eq '--force') {
                $force = 1;
            } elsif ($arg =~ /^-(?:t|l|h|V|r)$/ ||
                     $arg =~ /^--(?:test|list|help|version|license|recursive)$/) {
                $passthrough = 1;
            } elsif (!$is_bzip2 && ($arg eq '-S' || $arg eq '--suffix')) {
                $suffix = $args[++$i] // '';
            } elsif (!$is_bzip2 && $arg =~ /^--suffix=(.+)$/) {
                $suffix = $1;
            } elsif (!$is_bzip2 && $arg =~ /^-S(.+)$/) {
                $suffix = $1;
            }
            push @flags, $arg;
        } else {
            push @files, $arg;
        }
    }

    if ($passthrough || $to_stdout || !@files || !length($suffix)) {
        exec($real_bin, @args) or die "exec $real_bin: $!\n";
    }

    my $exit_code = 0;
    foreach my $in (@files) {
        if (!-f $in || -l $in) {
            $exit_code ||= (system($real_bin, @flags, '--', $in) != 0);
            next;
        }

        my $out;
        if ($decompress) {
            if ($in =~ /\Q$suffix\E$/i) {
                ($out = $in) =~ s/\Q$suffix\E$//i;
            } elsif ($is_bzip2 && $in =~ /\.tbz2?$/i) {
                ($out = $in) =~ s/\.tbz2?$/.tar/i;
            } elsif (!$is_bzip2 && $in =~ /\.tgz$/i) {
                ($out = $in) =~ s/\.tgz$/.tar/i;
            } else {
                $exit_code ||= (system($real_bin, @flags, '--', $in) != 0);
                next;
            }
        } else {
            $out = "$in$suffix";
        }

        my $scount = calc_stripe_count(-s $in);
        if ($scount > 1 && (!-e $out || $force) && is_lustre_path(dirname($out))) {
            unlink $out if $force && -e $out;
            if (precreate_striped($out, $scount)) {
                my @cmd = ($real_bin, '-c', @flags, '--', $in);
                if (run_with_stdout_file($out, @cmd)) {
                    my @st = stat($in);
                    if (@st) {
                        chmod($st[2] & 07777, $out);
                        utime($st[8], $st[9], $out);
                    }
                    unlink $in unless $keep;
                    next;
                }
                unlink $out if -e $out && -z $out;
            }
        }

        $exit_code ||= (system($real_bin, @flags, '--', $in) != 0);
    }

    return $exit_code;
}

##################
### tar engine ###
##################

sub handle_tar ($real_bin, @args) {
    my ($is_create, $archive, $archive_idx, $inline_f) = (0, undef, undef, 0);
    my @inputs;
    my $end_opts = 0;

    for (my $i = 0; $i < @args; $i++) {
        my $arg = $args[$i];
        if ($end_opts) {
            push @inputs, $arg;
            next;
        }
        if ($arg eq '--') {
            $end_opts = 1;
            next;
        }
        if ($i == 0 && $arg !~ /^-/) {
            # Old-style bundled tar options (e.g. `tar czf out.tar dir`)
            $is_create = 1 if $arg =~ /c/;
            if ($arg =~ /f/) {
                $archive = $args[++$i];
                $archive_idx = $i;
            }
            next;
        }
        if ($arg =~ /^--file=(.+)$/) {
            $archive = $1;
            $archive_idx = $i;
            $inline_f = 1;
        } elsif ($arg eq '-f' || $arg eq '--file') {
            $archive = $args[++$i];
            $archive_idx = $i;
        } elsif ($arg eq '--create') {
            $is_create = 1;
        } elsif ($arg =~ /^-[A-Za-z]*c[A-Za-z]*$/) {
            $is_create = 1;
            if ($arg =~ /^-[A-Za-z]*f$/) {
                $archive = $args[++$i];
                $archive_idx = $i;
            } elsif ($arg =~ /^-[A-Za-z]*f(.+)$/) {
                $archive = $1;
                $archive_idx = $i;
                $inline_f = 1;
            }
        } elsif ($arg =~ /^-/) {
            # Skip option argument for common value flags like -C, -T, -X
            if ($arg =~ /^-(?:C|T|X|b|L|V)$/ ||
                $arg =~ /^--(?:directory|files-from|exclude-from|blocking-factor|tape-length)$/) {
                $i++;
            }
        } else {
            push @inputs, $arg;
        }
    }

    if (!$is_create || !defined $archive || $archive eq '-' ||
        $archive =~ /^[^\/]+:/ || -e $archive || !@inputs ||
        !is_lustre_path(dirname($archive))) {
        exec($real_bin, @args) or die "exec $real_bin: $!\n";
    }

    my $total_bytes = 0;
    find({
        no_chdir => 1,
        wanted   => sub {
            return if -l $_;
            my $sz = -s $_;
            $total_bytes += $sz if defined $sz;
        },
    }, grep { -e $_ } @inputs);

    my $scount = calc_stripe_count($total_bytes);
    if ($scount > 1 && precreate_striped($archive, $scount)) {
        my @new_args = @args;
        if ($inline_f) {
            if ($new_args[$archive_idx] =~ /^--file=/) {
                $new_args[$archive_idx] = '--file=-';
            } else {
                $new_args[$archive_idx] =~ s/f.*$/f-/;
            }
        } else {
            $new_args[$archive_idx] = '-';
        }
        if (run_with_stdout_file($archive, $real_bin, @new_args)) {
            return 0;
        }
        unlink $archive if -e $archive && -z $archive;
        return 1;
    }

    exec($real_bin, @args) or die "exec $real_bin: $!\n";
}

####################
### rsync engine ###
####################

sub handle_rsync ($real_bin, @args) {
    my @paths = grep { !/^-/ } @args;
    if (scalar(@paths) == 2 && !grep { /^--(?:dry-run|list-only|remove-source-files)$/ || $_ eq '-n' } @args) {
        my ($src, $dst) = @paths;
        # Single local file copy where destination does not exist yet
        if ($src !~ /:/ && $dst !~ /:/ && -f $src && !-d $dst && !-e $dst) {
            my $scount = calc_stripe_count(-s $src);
            if ($scount > 1 && is_lustre_path(dirname($dst))) {
                if (precreate_striped($dst, $scount)) {
                    exec($real_bin, '--inplace', @args)
                        or die "exec $real_bin: $!\n";
                }
            }
        }
    }
    exec($real_bin, @args) or die "exec $real_bin: $!\n";
}

sub usage () {
    return << 'USAGE';
Usage:
  retools.pl <tool> [ARGS...]
  (or invoke via symlink: mbzip2, mbunzip2, mgzip, mgunzip, mrsync, mtar)

Supported tools:
  bzip2, bunzip2, gzip, gunzip, rsync, tar
USAGE
}