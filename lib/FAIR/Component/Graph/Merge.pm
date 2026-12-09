package FAIR::Component::Graph::Merge;

use strict;
use warnings;
use Getopt::Long qw(GetOptionsFromArray);
use Readonly;

use FAIR::Cache qw(
  load_graph
  save_graph
  graph_nodes
  graph_edges
  graph_has_node
  graph_add_node
  graph_get_node
  graph_has_edge
  graph_add_edge
  graph_get_edge
  new_graph
);
use Type::Params qw(signature);

use FAIR::Types qw(CliArguments);

our $VERSION = '0.0.3';

Readonly my $KEY_SEPARATOR => chr 0;

my $new_check = signature(method => 1, positional => [CliArguments]);

sub new {
    my @arguments = @_;
    my ($self, $message) = $new_check ->(@arguments);
    my ($graph_path, @seeds, @seed_graph_paths);

    GetOptionsFromArray(
        $message,
        'graph-path=s'      => \$graph_path,
        'seed=s'            => \@seeds,
        'seed-graph-path=s' => \@seed_graph_paths,
    );

    if (!defined $graph_path || $graph_path eq q{}) {
        return 0;
    }
    if (!@seeds) {
        return 0;
    }
    if (scalar @seeds != scalar @seed_graph_paths) {
        return 0;
    }

    my $merged_graph = new_graph(directed => 1);
    my %sources_by_node;

    for my $index (0 .. $#seeds) {
        my $seed       = $seeds[$index];
        my $seed_graph = load_graph($seed_graph_paths[$index]);

        if (!graph_has_node($seed_graph, $seed)) {
            graph_add_node($seed_graph, $seed, {});
        }

        _overlay_seed_graph($merged_graph, $seed_graph);
        for my $node_id (graph_nodes($seed_graph)) {
            push @{$sources_by_node{$node_id}}, $seed;
        }
    }

    for my $node_id (graph_nodes($merged_graph)) {
        my $attributes = graph_get_node($merged_graph, $node_id);
        $attributes -> {overlay_sources} = $sources_by_node{$node_id};
        graph_add_node($merged_graph, $node_id, $attributes);
    }

    save_graph($graph_path, $merged_graph);

    return {
        graph_path      => $graph_path,
        seeds           => [@seeds],
        sources_by_node => \%sources_by_node,
    };
}

sub _overlay_seed_graph {
    my ($merged_graph, $seed_graph) = @_;

    for my $node_id (graph_nodes($seed_graph)) {
        my $seed_attributes   = graph_get_node($seed_graph,   $node_id);
        my $merged_attributes = graph_get_node($merged_graph, $node_id) || {};
        graph_add_node($merged_graph, $node_id,
            _union_node_attributes($merged_attributes, $seed_attributes));
    }

    for my $edge (graph_edges($seed_graph)) {
        my ($source_id, $target_id, $seed_attributes) = @{$edge};
        if (!graph_has_edge($merged_graph, $source_id, $target_id)) {
            graph_add_edge($merged_graph, $source_id, $target_id,
                {%{$seed_attributes}});
            next;
        }
        my $merged_attributes =
          graph_get_edge($merged_graph, $source_id, $target_id);
        graph_add_edge($merged_graph, $source_id, $target_id,
            _union_edge_attributes($merged_attributes, $seed_attributes));
    }

    return;
}

sub _union_node_attributes {
    my ($merged_attributes, $seed_attributes) = @_;
    my %union = %{$merged_attributes};

    for my $key (keys %{$seed_attributes}) {
        my $seed_value = $seed_attributes -> {$key};
        if ($key eq 'count') {
            my $merged_count = $union{count} // 0;
            my $seed_count   = $seed_value   // 0;
            if ($seed_count > $merged_count) {
                $union{count} = $seed_count;
            }
            next;
        }
        if (!defined $union{$key} || $union{$key} eq q{}) {
            $union{$key} = $seed_value;
        }
    }

    return \%union;
}

sub _union_edge_attributes {
    my ($merged_attributes, $seed_attributes) = @_;
    my %union        = %{$merged_attributes};
    my @interactions = @{$merged_attributes -> {interactions} || []};
    my %merged_count;

    for my $interaction (@interactions) {
        $merged_count{_interaction_key($interaction)}++;
    }

    my %seed_count;
    for my $interaction (@{$seed_attributes -> {interactions} || []}) {
        my $key = _interaction_key($interaction);
        $seed_count{$key}++;
        if ($seed_count{$key} > ($merged_count{$key} // 0)) {
            push @interactions, $interaction;
        }
    }

    $union{interactions} = \@interactions;
    my $merged_weight = $merged_attributes -> {weight} // 0;
    my $seed_weight   = $seed_attributes   -> {weight} // 0;
    my $weight        = $merged_weight;
    if ($seed_weight > $weight) {
        $weight = $seed_weight;
    }
    if (scalar @interactions > $weight) {
        $weight = scalar @interactions;
    }
    $union{weight} = $weight;

    return \%union;
}

sub _interaction_key {
    my ($interaction) = @_;

    if (ref $interaction ne 'HASH') {
        return q{};
    }

    return join $KEY_SEPARATOR,
      map { $interaction -> {$_} // q{} } qw(type post_id timestamp);
}

1;
