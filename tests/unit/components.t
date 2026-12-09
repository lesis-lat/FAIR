#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../lib";

use Carp    qw(croak);
use English qw(-no_match_vars);
use File::Spec;
use HTTP::Tiny;
use JSON::PP;
use Readonly;
use Test::Exception;
use Test::More;

use FAIR::Cache qw(
  load_cache
  load_graph
  new_graph
  graph_add_node
  graph_add_edge
  graph_get_edge
  graph_get_node
  graph_has_node
  save_cache
  save_graph
);
use FAIR::Component::Graph::Connection;
use FAIR::Component::Graph::Merge;
use FAIR::Component::Graph::Score;
use FAIR::Component::Profile::Build;
use FAIR::Component::Profile::Report;
use FAIR::Component::Visualization::Render;
use FAIR::Test::Apify;
use FAIR::Test::Directory;
use FAIR::Test::Output;

our $VERSION = '0.1.0';

Readonly my $FOLLOWERS => 12;
Readonly my $COUNT     => 5;
Readonly my $WEIGHT    => 4;
Readonly my $THREE     => 3;

plan tests => 17;

my $workspace = FAIR::Test::Directory -> new();

sub path_for {
    my ($name) = @_;

    return File::Spec -> catfile($workspace, $name);
}

sub keys_file {
    my $path = path_for('keys.env');
    open my $handle, '>', $path or croak "cannot write $path: $OS_ERROR";
    print {$handle} "APIFY_TOKEN=test-token\n";
    close $handle or croak "cannot close $path: $OS_ERROR";
    return $path;
}

sub saved_graph {
    my ($name, $graph) = @_;

    my $path = path_for($name);
    save_graph($path, $graph);
    return $path;
}

subtest 'every component needs its paths' => sub {
    plan tests => 13;

    my $graph = saved_graph('needs.json', new_graph());

    is(FAIR::Component::Graph::Connection -> new([]),
        0, 'a connection needs a graph');
    is(
        FAIR::Component::Graph::Connection -> new(
            ['--graph-path' => $graph, '--seed' => 'a']),
        0,
        'a connection needs two seeds'
    );
    is(FAIR::Component::Graph::Merge -> new(['--seed' => 'a']),
        0, 'a merge needs a target');
    is(FAIR::Component::Graph::Merge -> new(['--graph-path' => $graph]),
        0, 'a merge needs seeds');
    is(
        FAIR::Component::Graph::Merge -> new(
            ['--graph-path' => $graph, '--seed' => 'a']),
        0,
        'a merge needs one graph per seed'
    );
    is(FAIR::Component::Graph::Score -> new(['--graph-path' => $graph]),
        0, 'a score needs a cache');
    is(FAIR::Component::Graph::Score -> new(['--cache-path' => 'c.json']),
        0, 'a score needs a graph');
    is(
        FAIR::Component::Graph::Score -> new(
            [
                '--cache-path' => 'c.json',
                '--graph-path' => $graph,
                '--username'   => q{},
            ]
        ),
        0,
        'a score needs a profile'
    );
    is(FAIR::Component::Profile::Report -> new(['--username' => 'a']),
        0, 'a report needs a cache');
    is(
        FAIR::Component::Profile::Report -> new(['--cache-path' => 'c.json']),
        0,
        'a report needs a profile'
    );
    is(
        FAIR::Component::Visualization::Render -> new(
            ['--graph-path' => $graph, '--output-file' => 'x.html']),
        0,
        'a render needs a cache'
    );
    is(
        FAIR::Component::Visualization::Render -> new(
            ['--cache-path' => 'c.json', '--output-file' => 'x.html']),
        0,
        'a render needs a graph'
    );
    is(
        FAIR::Component::Visualization::Render -> new(
            ['--cache-path' => 'c.json', '--graph-path' => $graph]),
        0,
        'a render needs an output file'
    );
};

subtest 'an empty path is no path' => sub {
    plan tests => 6;

    my %components = (
        'FAIR::Component::Graph::Connection' =>
          ['--seed' => 'a', '--seed' => 'b', '--graph-path'],
        'FAIR::Component::Graph::Merge' =>
          ['--seed' => 'a', '--seed-graph-path' => 'x', '--graph-path'],
        'FAIR::Component::Graph::Score' => [
            '--graph-path' => 'g.json',
            '--username'   => 'a',
            '--cache-path',
        ],
        'FAIR::Component::Profile::Build' => [
            '--cache-path' => 'c.json',
            '--graph-path' => 'g.json',
            '--username'   => 'alice',
            '--keys-path',
        ],
        'FAIR::Component::Profile::Report' =>
          ['--cache-path' => 'c.json', '--username'],
        'FAIR::Component::Visualization::Render' => [
            '--cache-path' => 'c.json',
            '--graph-path' => 'g.json',
            '--username'   => 'alice',
            '--output-file',
        ],
    );
    for my $component (sort keys %components) {
        is($component -> new([@{$components{$component}}, q{}]),
            0, "$component refuses an empty value");
    }
};

subtest 'the other empty paths are refused too' => sub {
    plan tests => 7;

    my @cases = (
        [
            'FAIR::Component::Graph::Score',
            ['--cache-path' => 'c.json', '--username' => 'a', '--graph-path'],
        ],
        [
            'FAIR::Component::Profile::Build',
            [
                '--graph-path' => 'g.json',
                '--keys-path'  => 'k',
                '--cache-path'
            ],
        ],
        [
            'FAIR::Component::Profile::Build',
            [
                '--cache-path' => 'c.json',
                '--keys-path'  => 'k',
                '--graph-path'
            ],
        ],
        [
            'FAIR::Component::Profile::Report',
            ['--username' => 'a', '--cache-path'],
        ],
        [
            'FAIR::Component::Visualization::Render',
            ['--graph-path' => 'g', '--output-file' => 'o', '--cache-path'],
        ],
        [
            'FAIR::Component::Visualization::Render',
            ['--cache-path' => 'c', '--output-file' => 'o', '--graph-path'],
        ],
        [
            'FAIR::Component::Visualization::Render',
            [
                '--cache-path'  => 'c',
                '--graph-path'  => 'g',
                '--output-file' => 'o',
                '--username'
            ],
        ],
    );
    for my $case (@cases) {
        my ($component, $arguments) = @{$case};
        is($component -> new([@{$arguments}, q{}]),
            0, "$component refuses an empty $arguments->[-1]");
    }
};

subtest 'a render needs someone to centre on' => sub {
    plan tests => 2;

    my $graph = saved_graph('centre.json', new_graph());
    my $page  = path_for('centre.html');

    is(
        FAIR::Component::Visualization::Render -> new(
            [
                '--cache-path'  => path_for('none.json'),
                '--graph-path'  => $graph,
                '--output-file' => $page,
            ]
        ),
        0,
        'without a profile nothing is drawn'
    );
    is(
        FAIR::Component::Visualization::Render -> new(
            [
                '--cache-path'  => path_for('none.json'),
                '--graph-path'  => $graph,
                '--output-file' => $page,
                '--seed'        => 'alice',
                '--username'    => q{},
            ]
        ),
        $page,
        'the first seed stands in for the profile'
    );
};

subtest 'an overlay render carries the report' => sub {
    plan tests => 3;

    my $graph = new_graph();
    graph_add_node($graph, 'alice', {overlay_sources => ['alice']});
    graph_add_node($graph, 'bob',   {overlay_sources => ['bob']});
    graph_add_edge($graph, 'alice', 'bob');
    my $page = path_for('overlay.html');

    FAIR::Component::Visualization::Render -> new(
        [
            '--cache-path'  => path_for('none.json'),
            '--graph-path'  => saved_graph('overlay.json', $graph),
            '--output-file' => $page,
            '--seed'        => 'alice',
            '--seed'        => 'bob',
            '--suspicious-calc',
        ]
    );
    open my $handle, '<', $page or croak "cannot read $page: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $html = <$handle>;
    close $handle or croak "cannot close $page: $OS_ERROR";
    my ($data) = $html =~ m{"application/json">(.*?)</script>}xms;
    my $payload = JSON::PP -> new -> decode($data);

    is_deeply(
        $payload -> {overlay}{seeds},
        ['alice', 'bob'],
        'the seeds are kept'
    );
    ok($payload -> {overlay}{pairs}[0]{is_direct}, 'the pair is direct');
    ok($payload -> {suspicious_calc}, 'the suspicion flag is passed');
};

subtest 'a connection report is built from a saved graph' => sub {
    plan tests => 1;

    my $graph = new_graph();
    graph_add_edge($graph, 'alice', 'bob');

    my $report = FAIR::Component::Graph::Connection -> new(
        [
            '--graph-path' => saved_graph('connection.json', $graph),
            '--seed'       => 'alice',
            '--seed'       => 'bob',
        ]
    );
    ok($report -> {pairs}[0]{is_direct}, 'the direct link is found');
};

subtest 'a merge marks where each account was seen' => sub {
    plan tests => 4;

    my $alice = new_graph();
    graph_add_edge($alice, 'alice', 'shared');
    my $bob = new_graph();
    graph_add_edge($bob, 'carol', 'shared');

    my $target = path_for('merged.json');
    my $result = FAIR::Component::Graph::Merge -> new(
        [
            '--graph-path'      => $target,
            '--seed'            => 'alice',
            '--seed-graph-path' => saved_graph('m-alice.json', $alice),
            '--seed'            => 'bob',
            '--seed-graph-path' => saved_graph('m-bob.json', $bob),
        ]
    );
    my $merged = load_graph($target);

    is_deeply($result -> {seeds}, ['alice', 'bob'], 'the seeds are listed');
    ok(graph_has_node($merged, 'bob'), 'a seed missing from its graph');
    is_deeply(
        graph_get_node($merged, 'shared') -> {overlay_sources},
        ['alice', 'bob'],
        'a shared account lists both'
    );
    is_deeply(graph_get_node($merged, 'carol') -> {overlay_sources},
        ['bob'], 'an account seen once lists one');
};

subtest 'a merge keeps the larger counts and fills gaps' => sub {
    plan tests => 4;

    my $earlier = new_graph();
    graph_add_node($earlier, 'x',
        {count => $COUNT, full_name => q{}, city => 'Lisbon'});
    graph_add_node($earlier, 'y', {count => 2});
    my $later = new_graph();
    graph_add_node($later, 'x',
        {count => 2, full_name => 'Xavier', city => 'Porto'});
    graph_add_node($later, 'y', {count => $THREE});
    graph_add_node($later, 'z', {count => undef});

    my $target = path_for('counts.json');
    FAIR::Component::Graph::Merge -> new(
        [
            '--graph-path'      => $target,
            '--seed'            => 'x',
            '--seed-graph-path' => saved_graph('c1.json', $earlier),
            '--seed'            => 'z',
            '--seed-graph-path' => saved_graph('c2.json', $later),
        ]
    );
    my $merged = load_graph($target);

    is_deeply(
        [@{graph_get_node($merged, 'x')}{qw(count full_name city)}],
        [$COUNT, 'Xavier', 'Lisbon'],
        'the larger count and the known values win'
    );
    is(graph_get_node($merged, 'y') -> {count},
        $THREE, 'a larger later count wins');
    is(graph_get_node($merged, 'z') -> {count},
        undef, 'a missing count stays missing');
    is_deeply(graph_get_node($merged, 'z') -> {overlay_sources},
        ['z'], 'the second seed owns its account');
};

subtest 'a merge keeps the larger edge' => sub {
    plan tests => 3;

    my $earlier = new_graph();
    graph_add_edge($earlier, 'a', 'b',
        {weight => 1, interactions => [{type => 'tag', post_id => 1}]});
    graph_add_edge($earlier, 'a', 'c', {weight => $WEIGHT});
    graph_add_edge($earlier, 'a', 'd',
        {weight => 1, interactions => ['odd']});
    my $later = new_graph();
    graph_add_edge(
        $later, 'a', 'b',
        {
            weight       => 1,
            interactions => [
                {type => 'tag',     post_id => 1},
                {type => 'comment', post_id => 1},
            ],
        }
    );
    graph_add_edge($later, 'a', 'c', {interactions => [{type => 'tag'}]});
    graph_add_edge($later, 'a', 'd', {weight => 2, interactions => ['odd']});
    $later -> {edges}{a}{e} = undef;
    graph_add_edge($earlier, 'a', 'e');

    my $target = path_for('edges.json');
    FAIR::Component::Graph::Merge -> new(
        [
            '--graph-path'      => $target,
            '--seed'            => 'a',
            '--seed-graph-path' => saved_graph('e1.json', $earlier),
            '--seed'            => 'b',
            '--seed-graph-path' => saved_graph('e2.json', $later),
        ]
    );
    my $merged = load_graph($target);

    is_deeply(
        graph_get_edge($merged, 'a', 'b'),
        {
            weight       => 2,
            interactions => [
                {type => 'tag',     post_id => 1},
                {type => 'comment', post_id => 1},
            ],
        },
        'the same interaction is kept once and the weight follows them'
    );
    is(graph_get_edge($merged, 'a', 'c') -> {weight},
        $WEIGHT, 'a heavier earlier edge keeps its weight');
    is(graph_get_edge($merged, 'a', 'd') -> {weight},
        2, 'a heavier later edge wins');
};

subtest 'a score is written back to the cache' => sub {
    plan tests => 2;

    my $graph = new_graph();
    graph_add_edge($graph, 'alice', 'leaf');
    my $cache_path = path_for('score-cache.json');
    save_cache($cache_path, {leaf => {latest_posts => []}});

    is(
        FAIR::Component::Graph::Score -> new(
            [
                '--cache-path' => $cache_path,
                '--graph-path' => saved_graph('score.json', $graph),
                '--username'   => 'alice',
            ]
        ),
        1,
        'the score ran'
    );
    ok(exists load_cache($cache_path) -> {leaf}{suspicious_score},
        'the leaf was scored');
};

subtest 'a report prints the cached profile' => sub {
    plan tests => 2;

    my $cache_path = path_for('report-cache.json');
    save_cache($cache_path, {alice => {full_name => 'Alice'}});

    is(
        FAIR::Component::Profile::Report -> new(
            ['--cache-path' => $cache_path, '--username' => 'bob']),
        0,
        'an unknown profile has no report'
    );
    is_deeply(
        JSON::PP -> new -> decode(
            FAIR::Component::Profile::Report -> new(
                ['--cache-path' => $cache_path, '--username' => 'alice'])
        ),
        {full_name => 'Alice'},
        'the profile is printed as JSON'
    );
};

subtest 'a build needs every path' => sub {
    plan tests => 3;

    my @complete = (
        '--cache-path' => path_for('b.json'),
        '--graph-path' => path_for('bg.json'),
        '--keys-path'  => path_for('bk.env'),
        '--username'   => 'alice',
    );
    for my $missing ('--cache-path', '--graph-path', '--keys-path') {
        my %options = @complete;
        delete $options{$missing};
        is(FAIR::Component::Profile::Build -> new([%options]),
            0, "a build without $missing does nothing");
    }
};

subtest 'a build explores and saves the profile' => sub {
    plan tests => 5;

    my @requests;
    no warnings 'once';
    local *HTTP::Tiny::post = FAIR::Test::Apify -> responder(
        profiles => {
            alice => {username => 'alice', followersCount => $FOLLOWERS},
        },
        posts    => {alice => [{id => 'p1', mentions => ['bob']}]},
        requests => \@requests,
    );

    my $cache_path = path_for('build-cache.json');
    my $graph_path = path_for('build-graph.json');
    my $run        = FAIR::Test::Output -> capture(
        sub {
            return FAIR::Component::Profile::Build -> new(
                [
                    '--cache-path' => $cache_path,
                    '--graph-path' => $graph_path,
                    '--keys-path'  => keys_file(),
                    '--username'   => 'alice',
                    '--depth'      => 1,
                    '--posts'      => 2,
                ]
            );
        }
    );

    is_deeply(
        $run -> {result}[0],
        {
            cache_path => $cache_path,
            graph_path => $graph_path,
            username   => 'alice',
        },
        'the paths are returned'
    );
    like($requests[0]{url}, qr/token=test-token\z/xms,
        'the named token is sent');
    is($requests[1]{body}{resultsLimit}, 2, 'the posts limit is used');
    is(load_cache($cache_path) -> {alice}{followers},
        $FOLLOWERS, 'the profile is cached');
    ok(graph_get_edge(load_graph($graph_path), 'alice', 'bob'),
        'the mention is in the graph');
};

subtest 'a build without the cache starts afresh' => sub {
    plan tests => 2;

    my $cache_path = path_for('fresh-cache.json');
    save_cache(
        $cache_path,
        {
            alice => {
                full_name    => 'Old',
                latest_posts => [],
                cache_meta   => {profile_cached_at => 1},
            },
        }
    );

    my @requests;
    no warnings 'once';
    local *HTTP::Tiny::post = FAIR::Test::Apify -> responder(
        profiles => {alice => {username => 'alice', fullName => 'New'}},
        requests => \@requests,
    );
    FAIR::Test::Output -> capture(
        sub {
            FAIR::Component::Profile::Build -> new(
                [
                    '--cache-path' => $cache_path,
                    '--graph-path' => path_for('fresh-graph.json'),
                    '--keys-path'  => keys_file(),
                    '--username'   => 'alice',
                    '--no-cache',
                    '--profile-ttl-hours' => 1,
                    '--posts-ttl-hours'   => 1,
                ]
            );
        }
    );

    is(scalar @requests, 2, 'the profile and its posts were fetched');
    is(load_cache($cache_path) -> {alice}{full_name},
        'New', 'the fresh profile replaced the old one');
};

subtest 'a render keeps the profile it was given' => sub {
    plan tests => 1;

    my $page = path_for('given.html');
    FAIR::Component::Visualization::Render -> new(
        [
            '--cache-path'  => path_for('none.json'),
            '--graph-path'  => saved_graph('given.json', new_graph()),
            '--output-file' => $page,
            '--username'    => 'bob',
            '--seed'        => 'alice',
            '--seed'        => 'bob',
        ]
    );
    open my $handle, '<', $page or croak "cannot read $page: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $html = <$handle>;
    close $handle or croak "cannot close $page: $OS_ERROR";
    my ($data) = $html =~ m{"application/json">(.*?)</script>}xms;

    is(
        JSON::PP -> new -> decode($data) -> {main_user},
        'bob',
        'the seeds do not replace an explicit profile'
    );
};

subtest 'interactions that differ only by zero are kept apart' => sub {
    plan tests => 1;

    my $earlier = new_graph();
    graph_add_edge($earlier, 'a', 'b',
        {interactions => [{type => 'tag', post_id => 0}]});
    my $later = new_graph();
    graph_add_edge($later, 'a', 'b',
        {interactions => [{type => 'tag', post_id => q{}}]});

    my $target = path_for('zero-ids.json');
    FAIR::Component::Graph::Merge -> new(
        [
            '--graph-path'      => $target,
            '--seed'            => 'a',
            '--seed-graph-path' => saved_graph('z1.json', $earlier),
            '--seed'            => 'b',
            '--seed-graph-path' => saved_graph('z2.json', $later),
        ]
    );

    is(
        scalar
          @{graph_get_edge(load_graph($target), 'a', 'b') -> {interactions}},
        2,
        'a zero post id is not an empty one'
    );
};

subtest 'the components reject arguments of the wrong shape' => sub {
    plan tests => 3;

    throws_ok { FAIR::Component::Graph::Merge -> new('--seed') }
    qr/did\snot\spass\stype\sconstraint/xms, 'the arguments are a list';
    throws_ok { FAIR::Component::Profile::Report -> new([{}]) }
    qr/did\snot\spass\stype\sconstraint/xms, 'the arguments are strings';
    throws_ok { FAIR::Component::Graph::Score -> new() }
    qr/Wrong\snumber\sof\sparameters/xms, 'the arguments are required';
};
