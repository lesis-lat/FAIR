#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../lib";

use Readonly;
use Test::More;

use File::Spec;
use JSON::PP;

use FAIR::Cache qw(
  new_graph
  graph_add_node
  graph_add_edge
  graph_get_edge
  graph_get_node
  graph_shortest_path
  graph_shared_neighbors
  load_graph
  save_graph
);
use FAIR::Component::Graph::Merge;
use FAIR::Test::Directory;
use FAIR::Graph         qw(build_overlay_report overlay_sources);
use FAIR::Visualization qw(render_html_document);

our $VERSION = '0.1.0';

Readonly my $THREE_SEEDS_PAIRS => 3;
Readonly my $TWO_HOPS          => 2;
Readonly my $CAROL_ACCOUNTS    => 3;
Readonly my $SHARED_WEIGHT     => 2;

plan tests => 6;

sub overlay_graph {
    my $graph = new_graph(directed => 1);

    graph_add_node($graph, 'alice',  {overlay_sources => ['alice']});
    graph_add_node($graph, 'bob',    {overlay_sources => ['alice', 'bob']});
    graph_add_node($graph, 'carol',  {overlay_sources => ['carol']});
    graph_add_node($graph, 'shared', {overlay_sources => ['alice', 'carol']});
    graph_add_node($graph, 'lonely', {overlay_sources => ['carol']});
    graph_add_edge($graph, 'alice',  'bob');
    graph_add_edge($graph, 'alice',  'shared');
    graph_add_edge($graph, 'shared', 'carol');
    graph_add_edge($graph, 'carol',  'lonely');

    return $graph;
}

subtest 'paths and shared neighbours walk the real neighbourhood' => sub {
    plan tests => 3;

    my $graph = overlay_graph();

    is_deeply(
        graph_shortest_path($graph, 'alice', 'carol'),
        ['alice', 'shared', 'carol'],
        'the path crosses the shared account'
    );
    is_deeply(
        graph_shortest_path($graph, 'alice', 'bob'),
        ['alice', 'bob'],
        'a direct edge is a one hop path'
    );
    is_deeply(graph_shared_neighbors($graph, 'alice', 'carol'),
        ['shared'], 'the shared neighbour is found');
};

subtest 'overlay sources are read from the node attributes' => sub {
    plan tests => 2;

    my $graph = overlay_graph();

    is_deeply(
        overlay_sources($graph, 'bob'),
        ['alice', 'bob'],
        'the sources of a shared account are listed'
    );
    is_deeply(overlay_sources($graph, 'missing'),
        [], 'an unknown account has no sources');
};

subtest 'every pair of profiles is reported' => sub {
    plan tests => 4;

    my $report =
      build_overlay_report(overlay_graph(), ['alice', 'bob', 'carol']);
    my %pairs =
      map { ("$_->{left}:$_->{right}" => $_) } @{$report -> {pairs}};

    is(scalar @{$report -> {pairs}},
        $THREE_SEEDS_PAIRS, 'three profiles make three pairs');
    ok($pairs{'alice:bob'}{is_direct}, 'alice and bob are directly linked');
    is($pairs{'alice:carol'}{path_length},
        $TWO_HOPS, 'alice reaches carol in two hops');
    is($report -> {seed_node_counts}{carol},
        $CAROL_ACCOUNTS, 'carol owns three accounts in the overlay');
};

subtest 'accounts present in several networks are ranked' => sub {
    plan tests => 3;

    my $report =
      build_overlay_report(overlay_graph(), ['alice', 'bob', 'carol']);
    my @bridge_ids = map { $_ -> {id} } @{$report -> {bridges}};

    is_deeply(
        [sort @bridge_ids],
        ['bob', 'shared'],
        'only accounts seen by two profiles are bridges'
    );
    my ($bob) = grep { $_ -> {id} eq 'bob' } @{$report -> {bridges}};
    ok($bob -> {is_seed}, 'a profile seen by another profile is flagged');
    is_deeply($bob -> {sources}, ['alice', 'bob'], 'the sources are kept');
};

subtest 'the page never lets profile data break out of its script' => sub {
    plan tests => 4;

    my $hostile_name = '</script><svg/onload=alert(1)><!--<script>';
    my $graph        = new_graph(directed => 1);
    graph_add_node($graph, 'alice', {full_name => $hostile_name});

    my $plain_html =
      render_html_document({graph => new_graph(directed => 1), cache => {}},
        'alice');
    my $html = render_html_document({graph => $graph, cache => {}}, 'alice');
    my ($data)             = $html =~ m{"application/json">(.*?)</script>}xms;
    my @closing_tags       = $html =~ m{</script}gixms;
    my @plain_closing_tags = $plain_html =~ m{</script}gixms;

    is(
        scalar @closing_tags,
        scalar @plain_closing_tags,
        'the name adds no closing script tag to the page'
    );
    unlike($data, qr{[<>&]}xms, 'no raw markup character reaches the data');
    unlike($html, qr{<svg/onload}xms, 'the injected element never appears');
    is(JSON::PP -> new -> decode($data) -> {nodes}[0]{full_name},
        $hostile_name, 'the name is shown exactly as written');
};

subtest 'an edge seen by several profiles is counted once' => sub {
    plan tests => 3;

    my $workspace = FAIR::Test::Directory -> new();
    my @message =
      ('--graph-path' => File::Spec -> catfile($workspace, 'merged.json'));

    for my $seed ('alice', 'bob') {
        my $graph = new_graph(directed => 1);
        graph_add_node($graph, $seed);
        graph_add_node($graph, 'x', {count => 2});
        graph_add_edge(
            $graph, 'x', 'y',
            {
                weight       => $SHARED_WEIGHT,
                interactions => [
                    {type => 'comment', post_id => 'p1'},
                    {type => 'comment', post_id => 'p1'},
                ],
            }
        );
        my $path = File::Spec -> catfile($workspace, "graph_${seed}.json");
        save_graph($path, $graph);
        push @message, '--seed' => $seed, '--seed-graph-path' => $path;
    }

    my $result = FAIR::Component::Graph::Merge -> new(\@message);
    my $merged = load_graph($result -> {graph_path});
    my $edge   = graph_get_edge($merged, 'x', 'y');

    is($edge -> {weight}, $SHARED_WEIGHT, 'the weight is not added up');
    is(scalar @{$edge -> {interactions}},
        $SHARED_WEIGHT,
        'repeated interactions within a profile are kept once per profile');
    is(graph_get_node($merged, 'x') -> {count},
        2, 'the account size is not added up');
};
