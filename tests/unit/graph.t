#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../lib";

use Test::Exception;
use Test::More;

use FAIR::Cache qw(
  new_graph
  graph_nodes
  graph_edges
  graph_has_node
  graph_add_node
  graph_get_node
  graph_has_edge
  graph_add_edge
  graph_get_edge
  graph_successors
  graph_predecessors
  graph_neighbors
  graph_degree
  graph_copy
  graph_subgraph
  graph_shortest_path
  graph_shared_neighbors
);

our $VERSION = '0.1.0';

plan tests => 7;

sub sample_graph {
    my $graph = new_graph(directed => 1);

    graph_add_node($graph, 'alice', {full_name => 'Alice'});
    graph_add_node($graph, 'bob');
    graph_add_node($graph, 'carol', {full_name => 'Carol'});
    graph_add_edge($graph, 'alice', 'bob', {weight => 2});
    graph_add_edge($graph, 'bob', 'carol');

    return $graph;
}

subtest 'a new graph starts empty' => sub {
    plan tests => 3;

    my $graph = new_graph(directed => 1);

    is($graph -> {directed}, 1, 'the graph remembers it is directed');
    is(scalar(my @nodes = graph_nodes($graph)), 0, 'it holds no nodes');
    is(scalar(my @edges = graph_edges($graph)), 0, 'it holds no edges');
};

subtest 'nodes carry their attributes' => sub {
    plan tests => 4;

    my $graph = sample_graph();

    ok(graph_has_node($graph,  'alice'), 'a added node is present');
    ok(!graph_has_node($graph, 'dave'),  'an unknown node is absent');
    is(graph_get_node($graph, 'alice') -> {full_name},
        'Alice', 'the attributes survive');
    is_deeply(graph_get_node($graph, 'bob'),
        {}, 'a node without attributes holds an empty set');
};

subtest 'edges carry their attributes and direction' => sub {
    plan tests => 4;

    my $graph = sample_graph();

    ok(graph_has_edge($graph,  'alice', 'bob'), 'the edge exists');
    ok(!graph_has_edge($graph, 'bob',   'alice'),
        'the reverse edge does not exist in a directed graph');
    is(graph_get_edge($graph, 'alice', 'bob') -> {weight},
        2, 'the edge attributes survive');
    is(scalar(my @edges = graph_edges($graph)), 2, 'both edges are listed');
};

subtest 'the neighbourhood is read in both directions' => sub {
    plan tests => 4;

    my $graph = sample_graph();

    is_deeply([graph_successors($graph, 'alice')],
        ['bob'], 'alice points at bob');
    is_deeply([graph_predecessors($graph, 'bob')],
        ['alice'], 'bob is pointed at by alice');
    my @neighbours = graph_neighbors($graph, 'bob');

    is_deeply(
        [sort @neighbours],
        ['alice', 'carol'],
        'bob neighbours both ends'
    );
    is(graph_degree($graph, 'bob'), 2, 'the degree counts both directions');
};

subtest 'a copy is independent of its origin' => sub {
    plan tests => 2;

    my $graph = sample_graph();
    my $copy  = graph_copy($graph);

    graph_add_node($copy, 'dave');

    ok(graph_has_node($copy,   'dave'), 'the copy took the new node');
    ok(!graph_has_node($graph, 'dave'), 'the origin was left alone');
};

subtest 'a subgraph keeps only the nodes it was given' => sub {
    plan tests => 3;

    my $graph    = sample_graph();
    my $subgraph = graph_subgraph($graph, ['alice', 'bob']);

    is(scalar(my @nodes = graph_nodes($subgraph)), 2, 'two nodes survived');
    ok(
        graph_has_edge($subgraph, 'alice', 'bob'),
        'an edge between surviving nodes is kept'
    );
    ok(!graph_has_node($subgraph, 'carol'), 'the excluded node is gone');
};

subtest 'the graph primitives reject arguments of the wrong shape' => sub {
    plan tests => 3;

    my $graph = sample_graph();

    throws_ok { graph_add_node('not a graph', 'alice') }
    qr/did\snot\spass\stype\sconstraint/xms, 'a graph is required';

    throws_ok { graph_add_node($graph, q{}) }
    qr/did\snot\spass\stype\sconstraint/xms, 'an empty node id is refused';

    throws_ok { graph_subgraph($graph, 'alice') }
    qr/did\snot\spass\stype\sconstraint/xms, 'the node list must be a list';
};
