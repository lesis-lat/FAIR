#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../lib";

use Carp    qw(croak);
use Cwd     qw(getcwd);
use English qw(-no_match_vars);
use File::Spec;
use Readonly;
use Test::Exception;
use Test::More;

use FAIR::Storage qw(data_directory data_path);
use FAIR::Test::Directory;

our $VERSION = '0.1.0';

Readonly my $PERMISSION_BITS => oct '0777';
Readonly my $PRIVATE_MODE    => oct '0700';

plan tests => 5;

my $origin    = getcwd();
my $workspace = FAIR::Test::Directory -> new();
chdir $workspace or croak "cannot enter $workspace: $OS_ERROR";

subtest 'the data lives in a private data directory by default' => sub {
    plan tests => 4;

    local $ENV{FAIR_DATA_DIR} = undef;
    is(data_directory(), 'data', 'the default directory is data');
    ok(-d 'data', 'the directory is created on first use');
    is((stat 'data')[2] & $PERMISSION_BITS & ~$PRIVATE_MODE,
        0, 'only the owner can read it');
    is(
        data_path('cache.json'),
        File::Spec -> catfile('data', 'cache.json'),
        'a file is placed inside it'
    );
};

subtest 'an empty setting falls back to the default' => sub {
    plan tests => 1;

    local $ENV{FAIR_DATA_DIR} = q{};
    is(data_directory(), 'data', 'the default directory is used');
};

subtest 'the directory can be chosen' => sub {
    plan tests => 2;

    my $chosen = File::Spec -> catdir($workspace, 'elsewhere', 'deep');
    local $ENV{FAIR_DATA_DIR} = $chosen;
    is(
        data_path('graph_alice.json'),
        File::Spec -> catfile($chosen, 'graph_alice.json'),
        'the chosen directory is used'
    );
    ok(-d $chosen, 'the nested directory is created');
};

subtest 'a directory that cannot be created is reported' => sub {
    plan tests => 1;

    my $blocker = File::Spec -> catfile($workspace, 'blocker');
    open my $handle, '>', $blocker or croak "cannot write: $OS_ERROR";
    close $handle or croak "cannot close: $OS_ERROR";

    local $ENV{FAIR_DATA_DIR} = File::Spec -> catdir($blocker, 'data');
    throws_ok { data_directory() }
    qr/Cannot\screate\sthe\sdata\sdirectory/xms, 'the failure is explained';
};

subtest 'a file name is required' => sub {
    plan tests => 1;

    throws_ok { data_path() }
    qr/Wrong\snumber\sof\sparameters/xms, 'the name is checked';
};

chdir $origin or croak "cannot return to $origin: $OS_ERROR";
