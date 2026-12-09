package FAIR::Handle;

use strict;
use warnings;
use Exporter 'import';
use Readonly;
use Type::Params    qw(signature);
use Types::Standard qw(Any ArrayRef Maybe Optional Str slurpy);

our $VERSION = '0.0.2';

our @EXPORT_OK = qw(is_valid_handle normalize_handle normalize_handle_list);

Readonly my $HANDLE_PATTERN => qr/\A[\w.]{1,30}\z/axms;

my $is_valid_handle_check = signature(positional => [Optional [Any]]);

sub is_valid_handle {
    my @arguments = @_;
    my ($handle) = $is_valid_handle_check ->(@arguments);

    if (!defined $handle || ref $handle) {
        return 0;
    }
    if ($handle =~ $HANDLE_PATTERN) {
        return 1;
    }
    return 0;
}

my $normalize_handle_check =
  signature(positional => [Optional [Maybe [Str]]]);

sub normalize_handle {
    my @arguments = @_;
    my ($raw_handle) = $normalize_handle_check ->(@arguments);

    if (!defined $raw_handle) {
        return {handle => q{}};
    }

    my $handle = $raw_handle;
    $handle =~ s/\A\s*[@]?\s*//xms;
    $handle =~ s/\s+\z//xms;
    if ($handle eq q{}) {
        return {handle => q{}};
    }
    if (!is_valid_handle($handle)) {
        return {
            handle => $handle,
            error  => "[ERROR] Invalid Instagram handle: $handle\n"
        };
    }

    return {handle => $handle};
}

my $normalize_handle_list_check =
  signature(positional => [slurpy ArrayRef [Maybe [Str]]]);

sub normalize_handle_list {
    my @arguments = @_;
    my ($raw_arguments) = $normalize_handle_list_check ->(@arguments);
    my @handles;
    my %seen;

    for my $argument (@{$raw_arguments}) {
        for my $raw_handle (split /,/xms, $argument // q{}) {
            my $normalized = normalize_handle($raw_handle);
            if (exists $normalized -> {error}) {
                return $normalized;
            }
            my $handle = $normalized -> {handle};
            if ($handle eq q{} || $seen{$handle}) {
                next;
            }
            $seen{$handle} = 1;
            push @handles, $handle;
        }
    }

    return {handles => \@handles};
}

1;
