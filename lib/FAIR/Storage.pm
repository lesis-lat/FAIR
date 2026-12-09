package FAIR::Storage;

use strict;
use warnings;
use Carp qw(croak);
use Exporter 'import';
use File::Path qw(make_path);
use File::Spec;
use Readonly;
use Type::Params    qw(signature);
use Types::Standard qw(Str);

our $VERSION = '0.0.1';

our @EXPORT_OK = qw(data_directory data_path);

Readonly my $DEFAULT_DATA_DIRECTORY => 'data';
Readonly my $PRIVATE_MODE           => oct '0700';

sub data_directory {
    my $directory = $ENV{FAIR_DATA_DIR};
    if (!defined $directory || $directory eq q{}) {
        $directory = $DEFAULT_DATA_DIRECTORY;
    }
    if (-d $directory) {
        return $directory;
    }

    make_path($directory, {mode => $PRIVATE_MODE, error => \my $errors});
    if (@{$errors}) {
        croak "Cannot create the data directory $directory\n";
    }
    return $directory;
}

my $data_path_check = signature(positional => [Str]);

sub data_path {
    my @arguments = @_;
    my ($name) = $data_path_check ->(@arguments);

    return File::Spec -> catfile(data_directory(), $name);
}

1;
