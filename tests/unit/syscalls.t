#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../lib";

use Carp           qw(croak);
use Encode         qw(encode);
use English        qw(-no_match_vars);
use Exporter       qw(import);
use Fcntl          qw(:flock);
use File::Basename qw(basename dirname);
use File::Spec;
use Getopt::Long qw(GetOptionsFromArray);
use HTTP::Tiny;
use JSON::PP;
use Readonly;
use Scalar::Util qw(refaddr weaken);
use Test::Exception;
use Test::More;
use Time::HiRes qw();
use Time::Piece;
use Time::Seconds         qw(ONE_HOUR);
use Type::Params          qw(signature);
use Types::Standard       qw(-types);
use Types::Common::String qw(NonEmptyStr);

use FAIR::Test::Directory;

our $VERSION = '0.1.0';

my %failing;

sub refuses {
    my ($call, @arguments) = @_;

    my $rule = $failing{$call};
    if (!$rule) {
        return 0;
    }
    my ($package) = caller 1;
    if ($package !~ /\AFAIR::/xms) {
        return 0;
    }
    return $rule ->(@arguments);
}

sub refuse {
    my $missing = File::Spec -> catfile(File::Spec -> rootdir(),
        'fair-test-missing', 'refused');
    return CORE::rename($missing, $missing);
}

sub while_failing {
    my ($call, $rule, $work) = @_;

    $failing{$call} = $rule;
    my $finished = eval {
        $work ->();
        1;
    };
    my $error = $EVAL_ERROR;
    delete $failing{$call};
    if (!$finished) {
        croak $error;
    }
    return;
}

BEGIN {
    *CORE::GLOBAL::open = sub (*;$@) {    ## no critic (ValuesAndExpressions::RequireInterpolationOfMetachars)
        if (refuses('open', @_)) {
            return refuse();
        }
        if (@_ == 2) {
            return CORE::open($_[0], $_[1]);
        }
        return CORE::open($_[0], $_[1], @_[2 .. $#_]);
    };
    *CORE::GLOBAL::close = sub (;*) {
        if (refuses('close', @_)) {
            CORE::close($_[0]);
            return refuse();
        }
        return CORE::close($_[0]);
    };
    *CORE::GLOBAL::flock = sub (*$) {
        if (refuses('flock', @_)) {
            return refuse();
        }
        return CORE::flock($_[0], $_[1]);
    };
    *CORE::GLOBAL::rename = sub ($$) {    ## no critic (ValuesAndExpressions::RequireInterpolationOfMetachars)
        if (refuses('rename', @_)) {
            return refuse();
        }
        return CORE::rename($_[0], $_[1]);
    };
}

use FAIR::API           qw(load_api_keys);
use FAIR::Cache         qw(load_cache load_graph new_graph save_cache);
use FAIR::Visualization qw(generate_html render_html_document);

plan tests => 8;

my $workspace = FAIR::Test::Directory -> new();

sub path_for {
    my ($name) = @_;

    return File::Spec -> catfile($workspace, $name);
}

sub write_raw {
    my ($name, $content) = @_;

    my $path = path_for($name);
    open my $handle, '>', $path or croak "cannot write $path: $OS_ERROR";
    print {$handle} $content;
    close $handle or croak "cannot close $path: $OS_ERROR";
    return $path;
}

sub on_path {
    my ($pattern) = @_;

    return sub {
        my (@arguments) = @_;

        return scalar grep { defined && !ref && /$pattern/xms } @arguments;
    };
}

sub always {
    return sub { return 1 };
}

subtest 'a keys file that cannot be opened is reported' => sub {
    plan tests => 1;

    my $path = write_raw('keys.env', "token\n");
    while_failing(
        open => on_path(qr/keys[.]env\z/xms),
        sub {
            throws_ok { load_api_keys($path) } qr/Cannot\sread/xms,
              'the open failure is explained';
        }
    );
};

subtest 'a keys file that cannot be closed is reported' => sub {
    plan tests => 1;

    my $path = write_raw('keys-close.env', "token\n");
    while_failing(
        close => always(),
        sub {
            throws_ok { load_api_keys($path) } qr/Cannot\sclose/xms,
              'the close failure is explained';
        }
    );
};

subtest 'a cache file that cannot be opened reads as empty' => sub {
    plan tests => 2;

    my $cache = write_raw('cache.json', '{"alice":{}}');
    my $graph = write_raw('graph.json', '{"nodes":[{"id":"alice"}]}');
    while_failing(
        open => on_path(qr/[.]json\z/xms),
        sub {
            is_deeply(load_cache($cache), {},          'the cache is empty');
            is_deeply(load_graph($graph), new_graph(), 'the graph is empty');
        }
    );
};

subtest 'a cache that cannot be locked is not written' => sub {
    plan tests => 2;

    while_failing(
        flock => always(),
        sub {
            throws_ok { save_cache(path_for('locked.json'), {}) }
            qr/Cannot\slock/xms, 'the lock failure is explained';
        }
    );
    while_failing(
        close => sub { return -e path_for('unlocked.json') },
        sub {
            throws_ok { save_cache(path_for('unlocked.json'), {}) }
            qr/Cannot\sunlock/xms, 'the unlock failure is explained';
        }
    );
};

subtest 'a cache that cannot be replaced is reported' => sub {
    plan tests => 2;

    my $path = path_for('replace.json');
    while_failing(
        rename => always(),
        sub {
            throws_ok { save_cache($path, {alice => {}}) }
            qr/Cannot\sreplace/xms, 'the rename failure is explained';
        }
    );
    ok(!-e $path, 'the old cache was not touched');
};

subtest 'a template that cannot be opened is reported' => sub {
    plan tests => 1;

    while_failing(
        open => on_path(qr/template[.]html\z/xms),
        sub {
            throws_ok {
                render_html_document({graph => new_graph()}, 'alice')
            }
            qr/Cannot\sread/xms, 'the open failure is explained';
        }
    );
};

subtest 'a template that cannot be closed is reported' => sub {
    plan tests => 1;

    while_failing(
        close => always(),
        sub {
            throws_ok {
                render_html_document({graph => new_graph()}, 'alice')
            }
            qr/Cannot\sclose/xms, 'the close failure is explained';
        }
    );
};

subtest 'a page that cannot be closed is reported' => sub {
    plan tests => 1;

    my $page = path_for('page.html');
    while_failing(
        close => sub { return -e $page },
        sub {
            throws_ok {
                generate_html({graph => new_graph()},
                    'alice', output_file => $page)
            }
            qr/Cannot\sclose\s.*page[.]html/xms,
              'the close failure is explained';
        }
    );
};
