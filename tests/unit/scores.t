#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../lib";

use Readonly;
use Test::Exception;
use Test::More;

use FAIR::Cache qw(new_graph graph_add_node graph_add_edge);
use FAIR::Graph qw(
  compute_suspicious_scores
  build_connection_report
  build_overlay_report
  overlay_sources
);

our $VERSION = '0.1.0';

Readonly my $PRECISION        => '%.6f';
Readonly my $REGULAR          => -1;
Readonly my $THOUSAND         => 1_000;
Readonly my $MIXED_SCORE      => 0.401_514;
Readonly my $MIXED_NO_POSTS   => 0.370_833;
Readonly my $MIXED_BURST      => -0.25;
Readonly my $FOLLOWERS        => 100;
Readonly my $MANY_FOLLOWERS   => 10_000;
Readonly my $LIKES            => 9;
Readonly my $BURST_ONLY       => 0.35;
Readonly my $BURST_AND_ENGAGE => 0.43;
Readonly my $NO_POSTS_SCORE   => 0.2;
Readonly my $LOW_ENGAGEMENT   => 0.2;
Readonly my $HALF_ENTROPY     => 1;
Readonly my $SPREAD_SCORE     => 0.491_667;
Readonly my $TWO_HOPS         => 2;
Readonly my $THREE            => 3;
Readonly my $FOUR             => 4;
Readonly my $EPOCH_MORNING    => 1_700_000_000;
Readonly my $EPOCH_HOUR_LATER => 1_700_003_600.5;

plan tests => 15;

sub rounded {
    my ($value) = @_;

    return sprintf $PRECISION, $value;
}

sub scored {
    my (%profile) = @_;

    my $graph = new_graph();
    graph_add_edge($graph, 'main', 'leaf');
    my $cache = {leaf => {username => 'aaaa', full_name => q{}, %profile}};
    compute_suspicious_scores($cache, $graph, 'main');
    return $cache -> {leaf}{suspicious_score};
}

subtest 'a profile without dated posts is scored on its identity' => sub {
    plan tests => 6;

    my $score = scored(latest_posts => [], followers => 0);

    is(
        rounded($score -> {final_score}),
        rounded($NO_POSTS_SCORE),
        'only engagement adds suspicion'
    );
    is($score -> {engagement_score}, 0, 'no followers means no engagement');
    is($score -> {username_entropy}, 0, 'a repeated letter has no entropy');
    is($score -> {name_entropy},     0, 'an empty name has no entropy');
    is($score -> {temporal_entropy}, 0, 'no dates means no spread');
    is($score -> {burstiness},       0, 'no dates means no burst');
};

subtest 'regular posting with strong engagement is mostly burst' => sub {
    plan tests => 3;

    my $score = scored(
        followers    => $FOLLOWERS,
        latest_posts => [
            {date => '2024-01-02T10:00:00Z',     likes    => $LIKES},
            {date => '2024-01-01T10:00:00.123Z', comments => 1},
        ],
    );

    is(rounded($score -> {final_score}),
        rounded($BURST_ONLY), 'two posts at the same hour look bursty');
    is($score -> {burstiness}, $REGULAR, 'equal gaps are perfectly regular');
    is($score -> {engagement_score}, 1,  'the engagement is high enough');
};

subtest 'weak engagement adds to the score' => sub {
    plan tests => 2;

    my $score = scored(
        followers    => $MANY_FOLLOWERS,
        latest_posts => [
            {date => '2024-01-01 10:00:00', likes => $LIKES, comments => 1},
            {date => '2024-01-03 10:00:00', likes => $LIKES, comments => 1},
        ],
    );

    is(
        rounded($score -> {engagement_score}),
        rounded($LOW_ENGAGEMENT),
        'the engagement is a fifth of the target'
    );
    is(
        rounded($score -> {final_score}),
        rounded($BURST_AND_ENGAGE),
        'the weak engagement is weighed in'
    );
};

subtest 'dates in every supported form are read' => sub {
    plan tests => 2;

    my $score = scored(
        followers    => $FOLLOWERS,
        latest_posts => [
            {date => $EPOCH_MORNING},
            {date => "$EPOCH_HOUR_LATER"},
            {date => 'next tuesday'},
            {date => q{}},
            {},
        ],
    );

    is(rounded($score -> {temporal_entropy}),
        rounded($HALF_ENTROPY), 'two readable dates in two hours');
    is(
        rounded($score -> {final_score}),
        rounded($SPREAD_SCORE),
        'the unreadable dates are ignored'
    );
};

subtest 'posts without dates still count for engagement' => sub {
    plan tests => 2;

    my $score = scored(
        followers    => $FOLLOWERS,
        latest_posts => [{likes => $LIKES}],
    );

    is($score -> {engagement_score}, 1, 'the likes are counted');
    is($score -> {burstiness},       0, 'but there is no timeline');
};

subtest 'every factor is weighed into the score' => sub {
    plan tests => 3;

    my $score = scored(
        username     => 'ab',
        full_name    => 'abcd',
        followers    => $THOUSAND,
        latest_posts => [
            {date => '2024-01-01 10:00:00', likes    => 1},
            {date => '2024-01-01 11:00:00', likes    => 2},
            {date => '2024-01-01 15:00:00', comments => 1},
        ],
    );

    is(rounded($score -> {final_score}),
        rounded($MIXED_SCORE), 'all five factors add up');
    is(
        rounded($score -> {burstiness}),
        rounded($MIXED_BURST),
        'uneven gaps are partly bursty'
    );
    is_deeply([@{$score}{qw(username_entropy name_entropy)}],
        [1, 2], 'the names carry entropy');
};

subtest 'the identity factors are weighed without posts' => sub {
    plan tests => 1;

    my $score = scored(
        username     => 'ab',
        full_name    => 'abcd',
        followers    => $THOUSAND,
        latest_posts => [],
    );
    is(
        rounded($score -> {final_score}),
        rounded($MIXED_NO_POSTS),
        'engagement and both names add up'
    );
};

subtest 'only leaves hanging from the main profile are scored' => sub {
    plan tests => 6;

    my $graph = new_graph();
    graph_add_edge($graph, 'main',   'leaf');
    graph_add_edge($graph, 'main',   'hub');
    graph_add_edge($graph, 'hub',    'other');
    graph_add_edge($graph, 'inward', 'main');
    graph_add_edge($graph, 'main',   'nameless');
    graph_add_edge($graph, 'main',   'postless');
    graph_add_edge($graph, 'main',   'nulled');

    my $cache = {
        main     => {latest_posts => []},
        leaf     => {latest_posts => []},
        hub      => {latest_posts => []},
        inward   => {latest_posts => []},
        postless => {},
        nulled   => {latest_posts => undef},
    };
    compute_suspicious_scores($cache, $graph, 'main');

    ok(exists $cache  -> {leaf}{suspicious_score}, 'a leaf is scored');
    ok(!exists $cache -> {main}{suspicious_score}, 'the main one is not');
    ok(!exists $cache -> {hub}{suspicious_score},  'a hub is not');
    ok(
        !exists $cache -> {inward}{suspicious_score},
        'an account pointing at the main one is not'
    );
    ok(
        !exists $cache -> {postless}{suspicious_score},
        'a profile never fetched with posts is not'
    );
    ok(
        exists $cache -> {nulled}{suspicious_score},
        'an empty post list is still scored'
    );
};

subtest 'a connection report describes the path' => sub {
    plan tests => 4;

    my $graph = new_graph();
    graph_add_edge($graph, 'bob',   'alice');
    graph_add_edge($graph, 'bob',   'carol');
    graph_add_edge($graph, 'carol', 'dave');
    graph_add_node($graph, 'lonely');

    my $direct = build_connection_report($graph, 'alice', 'bob');
    is_deeply(
        [@{$direct}{qw(has_connection is_direct path_length)}],
        [1, 1, 1],
        'an edge in the other direction is direct'
    );

    my $far = build_connection_report($graph, 'alice', 'dave');
    is_deeply(
        [@{$far}{qw(has_connection is_direct path_length)}],
        [1, 0, $THREE],
        'a longer path is counted in hops'
    );

    my $none = build_connection_report($graph, 'alice', 'lonely');
    is_deeply(
        [@{$none}{qw(has_connection is_direct path_length shared_count)}],
        [0, 0, 0, 0],
        'no path means no connection'
    );
    is_deeply(
        build_connection_report($graph, 'alice', 'carol')
          -> {shared_neighbors},
        ['bob'],
        'the shared neighbours are listed'
    );
};

subtest 'a path to oneself has no hops' => sub {
    plan tests => 1;

    my $graph = new_graph();
    graph_add_node($graph, 'alice');
    is(build_connection_report($graph, 'alice', 'alice') -> {path_length},
        0, 'the path holds one node');
};

subtest 'bridges are ranked by sources, then degree, then name' => sub {
    plan tests => 2;

    my $graph = new_graph();
    graph_add_node($graph, 'a',     {overlay_sources => ['a', 'b']});
    graph_add_node($graph, 'b',     {overlay_sources => ['b']});
    graph_add_node($graph, 'c',     {overlay_sources => ['c']});
    graph_add_node($graph, 'zed',   {overlay_sources => ['a', 'b', 'c']});
    graph_add_node($graph, 'hub',   {overlay_sources => ['a', 'b']});
    graph_add_node($graph, 'beta',  {overlay_sources => ['b', 'c']});
    graph_add_node($graph, 'alpha', {overlay_sources => ['a', 'c']});
    graph_add_edge($graph, 'a', 'hub');
    graph_add_edge($graph, 'b', 'hub');

    my $report = build_overlay_report($graph, ['a', 'b', 'c']);

    is_deeply(
        [map { $_ -> {id} } @{$report -> {bridges}}],
        ['zed', 'hub', 'a', 'alpha', 'beta'],
        'the ranking is stable'
    );
    is_deeply(
        $report -> {seed_node_counts},
        {a => $FOUR, b => $FOUR + 1, c => $FOUR},
        'each profile counts the accounts it saw'
    );
};

subtest 'foreign sources and empty edge lists are tolerated' => sub {
    plan tests => 2;

    my $graph = new_graph();
    graph_add_node($graph, 'a', {overlay_sources => ['a', 'stranger']});
    graph_add_node($graph, 'b', {overlay_sources => ['b']});
    $graph -> {edges}{ghost} = undef;

    my $report = build_overlay_report($graph, ['a', 'b']);
    is_deeply(
        $report -> {seed_node_counts},
        {a => 1, b => 1},
        'a source that is not a seed is not counted'
    );
    is($report -> {bridges}[0]{degree}, 0, 'the empty list adds no degree');
};

subtest 'sources come only from the overlay attribute' => sub {
    plan tests => 2;

    my $graph = new_graph();
    graph_add_node($graph, 'alice', {overlay_sources => 'alice'});
    graph_add_node($graph, 'bob',
        {overlay_sources => ['a', undef, q{}, 'b']});

    is_deeply(overlay_sources($graph, 'alice'),
        [], 'a single value is not a list');
    is_deeply(
        overlay_sources($graph, 'bob'),
        ['a', 'b'],
        'empty sources are dropped'
    );
};

subtest 'a pair of profiles is reported once' => sub {
    plan tests => 2;

    my $graph = new_graph();
    graph_add_edge($graph, 'a', 'x');
    graph_add_edge($graph, 'x', 'b');

    my $report = build_overlay_report($graph, ['a', 'b']);
    is(scalar @{$report -> {pairs}},       1, 'two profiles make one pair');
    is($report -> {pairs}[0]{path_length}, $TWO_HOPS, 'through x');
};

subtest 'the scoring helpers reject arguments of the wrong shape' => sub {
    plan tests => 4;

    my $graph = new_graph();

    throws_ok { compute_suspicious_scores([], $graph, 'main') }
    qr/did\snot\spass\stype\sconstraint/xms, 'the cache is a mapping';
    throws_ok { build_connection_report($graph, 'alice', q{}) }
    qr/did\snot\spass\stype\sconstraint/xms, 'both profiles are named';
    throws_ok { build_overlay_report($graph, 'alice') }
    qr/did\snot\spass\stype\sconstraint/xms, 'the seeds are a list';
    throws_ok { overlay_sources($graph, q{}) }
    qr/did\snot\spass\stype\sconstraint/xms, 'a node is named';
};
