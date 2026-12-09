package FAIR::Cache;

use strict;
use warnings;
use Exporter 'import';
use Carp    qw(croak);
use Encode  qw(encode);
use English qw(-no_match_vars);
use Fcntl   qw(:flock);
use JSON::PP;
use Readonly;
use Scalar::Util    qw(refaddr weaken);
use Time::HiRes     qw();
use Type::Params    qw(signature);
use Types::Standard qw(Maybe Optional Str);

use FAIR::Types qw(
  CacheData EdgeAttributes FilePath Flag NodeAttributes NodeId NodeIdList
  SocialGraph);

our $VERSION = '0.1.1';

Readonly my $STAT_INODE_INDEX => 1;
Readonly my $STAT_SIZE_INDEX  => 7;
Readonly my $STAT_MTIME_INDEX => 9;

my %own_writes;
my $json_codec        = _new_json_codec();
my $pretty_json_codec = _new_json_codec();
$pretty_json_codec -> pretty;

our @EXPORT_OK = qw(
  load_cache
  save_cache
  merge_cache_entries
  cache_is_own_write
  new_graph
  save_graph
  load_graph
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
  graph_merge
  graph_shortest_path
  graph_shared_neighbors
);

my $load_cache_check = signature(positional => [Optional [Maybe [Str]]]);

sub load_cache {
    my @arguments = @_;
    my ($path) = $load_cache_check ->(@arguments);
    if (!defined $path || !-e $path) {
        return {};
    }

    my $content = _read_file($path);
    if (!defined $content || $content eq q{}) {
        return {};
    }

    my $data;
    eval { $data = $json_codec -> decode($content); 1 } or return {};
    if (ref($data) eq 'HASH') {
        return $data;
    }
    return {};
}

my $save_cache_check = signature(positional => [FilePath, CacheData]);

sub save_cache {
    my @arguments = @_;
    my ($path, $data) = $save_cache_check ->(@arguments);

    _with_cache_lock(
        $path,
        sub {
            my $saved = {};
            if (!cache_is_own_write($path, $data)) {
                $saved = load_cache($path);
            }
            my $merged = merge_cache_entries($saved, $data);
            _write_file_atomically($path,
                $pretty_json_codec -> encode($merged));
            delete $own_writes{$path};
            if (!_holds_exactly($merged, $data)) {
                return;
            }
            $own_writes{$path} = {
                signature => _file_signature($path),
                data      => $data,
            };
            weaken $own_writes{$path}{data};
        }
    );
    return;
}

my $cache_is_own_write_check = signature(positional => [FilePath, CacheData]);

sub cache_is_own_write {
    my @arguments = @_;
    my ($path, $data) = $cache_is_own_write_check ->(@arguments);

    my $own_write = $own_writes{$path};
    if (!$own_write) {
        return 0;
    }
    if (!defined $own_write -> {data}
        || refaddr $own_write -> {data} != refaddr $data)
    {
        return 0;
    }
    my $signature = _file_signature($path);
    if ($signature eq q{}) {
        return 0;
    }
    if ($signature ne $own_write -> {signature}) {
        return 0;
    }
    return 1;
}

sub _holds_exactly {
    my ($merged, $data) = @_;

    for my $username (keys %{$merged}) {
        if (!exists $data -> {$username}) {
            return 0;
        }
        if (($merged -> {$username} // q{}) ne ($data -> {$username} // q{}))
        {
            return 0;
        }
    }

    return 1;
}

sub _file_signature {
    my ($path) = @_;

    my @status = Time::HiRes::stat($path);
    if (!@status) {
        return q{};
    }
    return join q{:}, $status[$STAT_INODE_INDEX], $status[$STAT_SIZE_INDEX],
      $status[$STAT_MTIME_INDEX];
}

sub _with_cache_lock {
    my ($path, $work) = @_;

    open my $lock, '>>', "${path}.lock"
      or croak "Cannot lock $path: $OS_ERROR";
    flock $lock, LOCK_EX or croak "Cannot lock $path: $OS_ERROR";
    $work ->();
    close $lock or croak "Cannot unlock $path: $OS_ERROR";
    return;
}

my $merge_cache_entries_check =
  signature(positional => [CacheData, CacheData]);

sub merge_cache_entries {
    my @arguments = @_;
    my ($saved, $current) = $merge_cache_entries_check ->(@arguments);
    my %merged = %{$saved};

    for my $username (keys %{$current}) {
        if (!exists $merged{$username}) {
            $merged{$username} = $current -> {$username};
            next;
        }
        if (_cached_at($merged{$username}) >
            _cached_at($current -> {$username}))
        {
            next;
        }
        $merged{$username} = $current -> {$username};
    }

    return \%merged;
}

sub _cached_at {
    my ($entry) = @_;

    if (ref $entry ne 'HASH' || ref $entry -> {cache_meta} ne 'HASH') {
        return 0;
    }

    my $latest = 0;
    for my $field ('profile_cached_at', 'posts_cached_at') {
        my $value = $entry -> {cache_meta}{$field};
        if (defined $value && $value =~ /\A\d+\z/xms && $value > $latest) {
            $latest = $value;
        }
    }

    return $latest;
}

my $new_graph_check =
  signature(named => [directed => Optional [Maybe [Flag]]], bless => 0);

sub new_graph {
    my @arguments = @_;
    my ($args) = $new_graph_check ->(@arguments);

    my $directed = 1;
    if (exists $args -> {directed}) {
        $directed = $args -> {directed};
    }
    my $directed_value = 0;
    if ($directed) {
        $directed_value = 1;
    }
    return {
        directed => $directed_value,
        nodes    => {},
        edges    => {},
    };
}

my $save_graph_check =
  signature(positional => [FilePath, Optional [Maybe [SocialGraph]]]);

sub save_graph {
    my @arguments = @_;
    my ($path, $graph) = $save_graph_check ->(@arguments);
    if (!$graph) {
        $graph = new_graph();
    }

    my $directed_flag = JSON::PP::false;
    if ($graph -> {directed}) {
        $directed_flag = JSON::PP::true;
    }
    my $payload = {
        directed => $directed_flag,
        nodes    => [],
        edges    => [],
    };

    for my $node_id (sort keys %{$graph -> {nodes}}) {
        push @{$payload -> {nodes}},
          {
            id         => $node_id,
            attributes =>
              _coerce_json_attributes($graph -> {nodes}{$node_id}),
          };
    }

    for my $source (sort keys %{$graph -> {edges}}) {
        for my $target (sort keys %{$graph -> {edges}{$source} || {}}) {
            push @{$payload -> {edges}},
              {
                source     => $source,
                target     => $target,
                attributes => _coerce_json_attributes(
                    $graph -> {edges}{$source}{$target}
                ),
              };
        }
    }

    _write_file($path, $pretty_json_codec -> encode($payload));
    return;
}

my $load_graph_check = signature(positional => [Optional [Maybe [Str]]]);

sub load_graph {
    my @arguments = @_;
    my ($path) = $load_graph_check ->(@arguments);
    if (!defined $path || !-e $path) {
        return new_graph(directed => 1);
    }

    my $content = _read_file($path);
    my $payload;
    eval { $payload = $json_codec -> decode($content); 1 }
      or return new_graph(directed => 1);
    if (ref $payload ne 'HASH') {
        return new_graph(directed => 1);
    }

    my $directed_value = 0;
    if ($payload -> {directed}) {
        $directed_value = 1;
    }
    my $graph = new_graph(directed => $directed_value);

    for my $node (_json_list($payload -> {nodes})) {
        my $node_id = $node -> {id};
        if (!defined $node_id || $node_id eq q{}) {
            next;
        }
        my $attributes = {};
        if (ref($node -> {attributes}) eq 'HASH') {
            $attributes = $node -> {attributes};
        }
        $graph -> {nodes}{$node_id} = $attributes;
    }

    for my $edge (_json_list($payload -> {edges})) {
        my $source = $edge -> {source};
        my $target = $edge -> {target};
        if (!defined $source || !defined $target) {
            next;
        }

        my $attrs = {};
        if (ref($edge -> {attributes}) eq 'HASH') {
            $attrs = $edge -> {attributes};
        }
        $graph -> {edges}{$source}{$target} = $attrs;
        if (!$graph -> {directed}) {
            $graph -> {edges}{$target}{$source} = {%{$attrs}};
        }

        $graph -> {nodes}{$source} ||= {};
        $graph -> {nodes}{$target} ||= {};
    }

    return $graph;
}

my $graph_nodes_check = signature(positional => [SocialGraph]);

sub graph_nodes {
    my @arguments = @_;
    my ($graph) = $graph_nodes_check ->(@arguments);
    return keys %{$graph -> {nodes}};
}

my $graph_edges_check = signature(positional => [SocialGraph]);

sub graph_edges {
    my @arguments = @_;
    my ($graph) = $graph_edges_check ->(@arguments);
    my @edges;
    for my $source (keys %{$graph -> {edges}}) {
        for my $target (keys %{$graph -> {edges}{$source} || {}}) {
            push @edges,
              [$source, $target, $graph -> {edges}{$source}{$target}];
        }
    }
    return @edges;
}

my $graph_has_node_check = signature(positional => [SocialGraph, NodeId]);

sub graph_has_node {
    my @arguments = @_;
    my ($graph, $node) = $graph_has_node_check ->(@arguments);
    return exists($graph -> {nodes}{$node});
}

my $graph_add_node_check = signature(
    positional => [SocialGraph, NodeId, Optional [Maybe [NodeAttributes]]]);

sub graph_add_node {
    my @arguments = @_;
    my ($graph, $node, $attrs) = $graph_add_node_check ->(@arguments);
    $attrs ||= {};
    $graph -> {nodes}{$node} ||= {};
    for my $key (keys %{$attrs}) {
        $graph -> {nodes}{$node}{$key} = $attrs -> {$key};
    }
    return;
}

my $graph_get_node_check = signature(positional => [SocialGraph, NodeId]);

sub graph_get_node {
    my @arguments = @_;
    my ($graph, $node) = $graph_get_node_check ->(@arguments);
    return $graph -> {nodes}{$node};
}

my $graph_has_edge_check =
  signature(positional => [SocialGraph, NodeId, NodeId]);

sub graph_has_edge {
    my @arguments = @_;
    my ($graph, $source, $target) = $graph_has_edge_check ->(@arguments);
    return exists _targets($graph, $source) -> {$target};
}

my $graph_add_edge_check = signature(positional =>
      [SocialGraph, NodeId, NodeId, Optional [Maybe [EdgeAttributes]]]);

sub _targets {
    my ($graph, $source) = @_;

    return $graph -> {edges}{$source} || {};
}

sub graph_add_edge {
    my @arguments = @_;
    my ($graph, $source, $target, $attrs) =
      $graph_add_edge_check ->(@arguments);
    $attrs ||= {};
    $graph -> {edges}{$source} ||= {};
    $graph -> {edges}{$source}{$target} ||= {};
    for my $key (keys %{$attrs}) {
        $graph -> {edges}{$source}{$target}{$key} = $attrs -> {$key};
    }

    $graph -> {nodes}{$source} ||= {};
    $graph -> {nodes}{$target} ||= {};

    if (!$graph -> {directed}) {
        $graph -> {edges}{$target} ||= {};
        $graph -> {edges}{$target}{$source} =
          {%{$graph -> {edges}{$source}{$target}}};
    }
    return;
}

my $graph_get_edge_check =
  signature(positional => [SocialGraph, NodeId, NodeId]);

sub graph_get_edge {
    my @arguments = @_;
    my ($graph, $source, $target) = $graph_get_edge_check ->(@arguments);
    return _targets($graph, $source) -> {$target};
}

my $graph_successors_check = signature(positional => [SocialGraph, NodeId]);

sub graph_successors {
    my @arguments = @_;
    my ($graph, $node) = $graph_successors_check ->(@arguments);
    return keys %{$graph -> {edges}{$node} || {}};
}

my $graph_predecessors_check = signature(positional => [SocialGraph, NodeId]);

sub graph_predecessors {
    my @arguments = @_;
    my ($graph, $node) = $graph_predecessors_check ->(@arguments);
    my @pred;
    for my $source (keys %{$graph -> {edges}}) {
        if (exists _targets($graph, $source) -> {$node}) {
            push @pred, $source;
        }
    }
    return @pred;
}

my $graph_neighbors_check = signature(positional => [SocialGraph, NodeId]);

sub graph_neighbors {
    my @arguments = @_;
    my ($graph, $node) = $graph_neighbors_check ->(@arguments);
    my %neighbors;
    for my $successor (graph_successors($graph, $node)) {
        $neighbors{$successor} = 1;
    }
    for my $predecessor (graph_predecessors($graph, $node)) {
        $neighbors{$predecessor} = 1;
    }
    return keys %neighbors;
}

my $graph_degree_check = signature(positional => [SocialGraph, NodeId]);

sub graph_degree {
    my @arguments = @_;
    my ($graph, $node) = $graph_degree_check ->(@arguments);
    my $degree = scalar(graph_successors($graph, $node)) +
      scalar(graph_predecessors($graph, $node));
    return $degree;
}

my $graph_copy_check = signature(positional => [SocialGraph]);

sub graph_copy {
    my @arguments = @_;
    my ($graph)   = $graph_copy_check ->(@arguments);
    my $json      = $json_codec -> encode($graph);
    return $json_codec -> decode($json);
}

my $graph_subgraph_check = signature(positional => [SocialGraph, NodeIdList]);

sub graph_subgraph {
    my @arguments = @_;
    my ($graph, $allowed_nodes) = $graph_subgraph_check ->(@arguments);
    my %allowed = map { $_ => 1 } @{$allowed_nodes};

    my $sub = new_graph(directed => $graph -> {directed});
    for my $node (keys %allowed) {
        if (!exists $graph -> {nodes}{$node}) {
            next;
        }
        $sub -> {nodes}{$node} = {%{$graph -> {nodes}{$node} || {}}};
    }

    for my $source (keys %{$graph -> {edges}}) {
        if (!$allowed{$source}) {
            next;
        }
        for my $target (keys %{$graph -> {edges}{$source} || {}}) {
            if (!$allowed{$target}) {
                next;
            }
            graph_add_edge($sub, $source, $target,
                {%{$graph -> {edges}{$source}{$target} || {}}});
        }
    }

    return $sub;
}

my $graph_merge_check = signature(positional => [SocialGraph, SocialGraph]);

sub graph_merge {
    my @arguments = @_;
    my ($left_graph, $right_graph) = $graph_merge_check ->(@arguments);
    my $merged_graph = new_graph(directed => 1);

    if (!$left_graph -> {directed}) {
        $merged_graph -> {directed} = 0;
    }
    if (!$right_graph -> {directed}) {
        $merged_graph -> {directed} = 0;
    }

    _merge_graph_into_target($merged_graph, $left_graph);
    _merge_graph_into_target($merged_graph, $right_graph);
    return $merged_graph;
}

my $graph_shortest_path_check =
  signature(positional => [SocialGraph, NodeId, NodeId]);

sub graph_shortest_path {
    my @arguments = @_;
    my ($graph, $start_node, $end_node) =
      $graph_shortest_path_check ->(@arguments);
    if (!graph_has_node($graph, $start_node)) {
        return [];
    }
    if (!graph_has_node($graph, $end_node)) {
        return [];
    }
    if ($start_node eq $end_node) {
        return [$start_node];
    }

    my $adjacency = _undirected_adjacency($graph);
    my %previous  = ($start_node => undef);
    my @queue     = ($start_node);
    my $index     = 0;

    while ($index < scalar @queue) {
        my $current_node = $queue[$index];
        $index = $index + 1;

        for my $neighbor (
            sort { $a cmp $b }
            keys %{$adjacency -> {$current_node} || {}}
          )
        {
            if (exists $previous{$neighbor}) {
                next;
            }
            $previous{$neighbor} = $current_node;
            if ($neighbor eq $end_node) {
                return _walk_back(\%previous, $end_node);
            }
            push @queue, $neighbor;
        }
    }

    return [];
}

sub _undirected_adjacency {
    my ($graph) = @_;
    my %adjacency;

    my $edges = $graph -> {edges};
    for my $source (keys %{$edges}) {
        for my $target (keys %{$edges -> {$source} || {}}) {
            $adjacency{$source}{$target} = 1;
            $adjacency{$target}{$source} = 1;
        }
    }

    return \%adjacency;
}

sub _walk_back {
    my ($previous, $end_node) = @_;
    my @path = ($end_node);

    my $step = $previous -> {$end_node};
    while (defined $step) {
        unshift @path, $step;
        $step = $previous -> {$step};
    }

    return \@path;
}

my $graph_shared_neighbors_check =
  signature(positional => [SocialGraph, NodeId, NodeId]);

sub graph_shared_neighbors {
    my @arguments = @_;
    my ($graph, $left_node, $right_node) =
      $graph_shared_neighbors_check ->(@arguments);
    my %left_neighbors = map { $_ => 1 } graph_neighbors($graph, $left_node);
    my @shared_neighbors;

    for my $neighbor (sort { $a cmp $b } graph_neighbors($graph, $right_node))
    {
        if (!$left_neighbors{$neighbor}) {
            next;
        }
        push @shared_neighbors, $neighbor;
    }

    return \@shared_neighbors;
}

sub _merge_graph_into_target {
    my ($target_graph, $source_graph) = @_;

    for my $node_id (graph_nodes($source_graph)) {
        my $source_attributes = graph_get_node($source_graph, $node_id) || {};
        if (!graph_has_node($target_graph, $node_id)) {
            graph_add_node($target_graph, $node_id, {%{$source_attributes}});
            next;
        }

        my $target_attributes = graph_get_node($target_graph, $node_id);
        _merge_node_attributes($target_attributes, $source_attributes);
        graph_add_node($target_graph, $node_id, $target_attributes);
    }

    for my $edge (graph_edges($source_graph)) {
        my ($source_id, $target_id, $source_attributes) = @{$edge};
        if (!graph_has_edge($target_graph, $source_id, $target_id)) {
            graph_add_edge($target_graph, $source_id, $target_id,
                {%{$source_attributes || {}}});
            next;
        }

        my $target_attributes =
          graph_get_edge($target_graph, $source_id, $target_id);
        _merge_edge_attributes($target_attributes, $source_attributes || {});
        graph_add_edge($target_graph, $source_id, $target_id,
            $target_attributes);
    }

    return;
}

sub _merge_node_attributes {
    my ($target_attributes, $source_attributes) = @_;

    for my $key (keys %{$source_attributes}) {
        my $source_value = $source_attributes -> {$key};
        if (!exists $target_attributes -> {$key}) {
            $target_attributes -> {$key} = $source_value;
            next;
        }

        if ($key eq 'count') {
            my $target_count = $target_attributes -> {$key} // 0;
            my $source_count = $source_value                // 0;
            $target_attributes -> {$key} = $target_count + $source_count;
            next;
        }

        if (!defined $target_attributes -> {$key}
            || $target_attributes -> {$key} eq q{})
        {
            $target_attributes -> {$key} = $source_value;
        }
    }

    return;
}

sub _merge_edge_attributes {
    my ($target_attributes, $source_attributes) = @_;

    my $target_weight = $target_attributes -> {weight} // 0;
    my $source_weight = $source_attributes -> {weight} // 0;
    $target_attributes -> {weight} = $target_weight + $source_weight;

    my @target_interactions = @{$target_attributes -> {interactions} || []};
    my @source_interactions = @{$source_attributes -> {interactions} || []};
    $target_attributes -> {interactions} =
      [@target_interactions, @source_interactions];
    return;
}

sub _coerce_json_attributes {
    my ($attributes) = @_;
    $attributes ||= {};

    my $ok = eval { $json_codec -> encode($attributes); 1 };
    if ($ok) {
        return $attributes;
    }

    my %coerced;
    for my $key (keys %{$attributes}) {
        my $value         = $attributes -> {$key};
        my $coerced_value = q{};
        if (defined $value) {
            $coerced_value = "$value";
        }
        $coerced{$key} = $coerced_value;
    }
    return \%coerced;
}

sub _json_list {
    my ($value) = @_;

    if (ref $value ne 'ARRAY') {
        return;
    }
    return grep { ref eq 'HASH' } @{$value};
}

sub _new_json_codec {
    my $backend = 'JSON::PP';
    if (eval { require Cpanel::JSON::XS; 1 }) {
        $backend = 'Cpanel::JSON::XS';
    }
    my $codec = $backend -> new;
    $codec -> utf8;
    return $codec;
}

sub _read_file {
    my ($path) = @_;
    open my $fh, '<:encoding(UTF-8)', $path or return;
    my @lines   = <$fh>;
    my $content = join q{}, @lines;
    close $fh or croak "Cannot close $path: $OS_ERROR";
    return $content;
}

sub _write_file_atomically {
    my ($path, $content) = @_;

    my $temporary_path = "${path}.tmp.${PROCESS_ID}";
    _write_file($temporary_path, $content);
    rename $temporary_path, $path
      or croak "Cannot replace $path: $OS_ERROR";
    return;
}

sub _write_file {
    my ($path, $content) = @_;

    my $bytes = encode('UTF-8', $content);
    open my $fh, '>:raw', $path or croak "Cannot write $path: $OS_ERROR";
    my $written = print {$fh} $bytes;
    my $closed  = close $fh;
    if (!$written) {
        croak "Cannot write $path: $OS_ERROR";
    }
    if (!$closed) {
        croak "Cannot close $path: $OS_ERROR";
    }
    return;
}

1;
