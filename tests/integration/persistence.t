#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../lib";

use File::Spec;
use Readonly;
use Test::More;

use FAIR::Cache qw(
  new_graph
  graph_add_node
  graph_add_edge
  graph_nodes
  graph_edges
  graph_get_node
  graph_get_edge
  graph_has_edge
  graph_merge
  load_cache
  save_cache
  load_graph
  save_graph
);
use FAIR::Test::Directory;

our $VERSION = '0.1.0';

Readonly my $MERGED_NODES => 3;

plan tests => 5;

my $workspace = FAIR::Test::Directory -> new();

sub path_for {
    my ($name) = @_;

    return File::Spec -> catfile($workspace, $name);
}

subtest 'a missing cache reads as empty' => sub {
    plan tests => 2;

    is_deeply(load_cache(path_for('absent.json')),
        {}, 'an absent file yields an empty cache');
    is_deeply(load_cache(undef), {},
        'an undefined path yields an empty cache');
};

subtest 'a cache survives a round trip' => sub {
    plan tests => 2;

    my $path  = path_for('cache.json');
    my $cache = {
        alice => {full_name => 'Alice', followers => 10},
        bob   => {full_name => 'Bob'},
    };

    save_cache($path, $cache);

    ok(-f $path, 'the cache reached disk');
    is_deeply(load_cache($path), $cache, 'the cache came back unchanged');
};

subtest 'a missing graph reads as a fresh graph' => sub {
    plan tests => 2;

    my $graph = load_graph(path_for('absent-graph.json'));

    is(scalar(my @nodes = graph_nodes($graph)), 0, 'the graph is empty');
    is($graph -> {directed}, 1, 'the graph defaults to directed');
};

subtest 'a graph survives a round trip' => sub {
    plan tests => 5;

    my $path  = path_for('graph.json');
    my $graph = new_graph(directed => 1);

    graph_add_node($graph, 'alice', {full_name => 'Alice', count => 3});
    graph_add_node($graph, 'bob',   {full_name => 'Bob'});
    graph_add_edge($graph, 'alice', 'bob', {interaction => 'comment'});

    save_graph($path, $graph);

    ok(-f $path, 'the graph reached disk');

    my $restored = load_graph($path);

    is(scalar(my @nodes = graph_nodes($restored)), 2, 'both nodes came back');
    is(scalar(my @edges = graph_edges($restored)), 1, 'the edge came back');
    is(graph_get_node($restored, 'alice') -> {full_name},
        'Alice', 'the node attributes came back');
    is(graph_get_edge($restored, 'alice', 'bob') -> {interaction},
        'comment', 'the edge attributes came back');
};

subtest 'two stored graphs merge into one' => sub {
    plan tests => 3;

    my $first_graph = new_graph(directed => 1);
    graph_add_node($first_graph, 'alice', {full_name => 'Alice'});
    graph_add_node($first_graph, 'bob');
    graph_add_edge($first_graph, 'alice', 'bob');

    my $second_graph = new_graph(directed => 1);
    graph_add_node($second_graph, 'bob');
    graph_add_node($second_graph, 'carol', {full_name => 'Carol'});
    graph_add_edge($second_graph, 'bob', 'carol');

    save_graph(path_for('first.json'),  $first_graph);
    save_graph(path_for('second.json'), $second_graph);

    my $merged = graph_merge(
        load_graph(path_for('first.json')),
        load_graph(path_for('second.json'))
    );

    is(scalar(my @nodes = graph_nodes($merged)),
        $MERGED_NODES, 'the union of the nodes is kept');
    ok(graph_has_edge($merged, 'alice', 'bob'),   'the first edge survived');
    ok(graph_has_edge($merged, 'bob',   'carol'), 'the second edge survived');
};
