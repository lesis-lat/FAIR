package FAIR::Visualization;

use strict;
use warnings;
use Exporter 'import';
use Carp           qw(croak);
use Encode         qw(encode);
use English        qw(-no_match_vars);
use File::Basename qw(basename dirname);
use File::Spec;
use JSON::PP;
use Readonly;
use Time::Piece;
use Type::Params    qw(signature);
use Types::Standard qw(Maybe Optional Str);

use FAIR::Types qw(FilePath Flag OverlayReport SocialGraphBundle Username);

use FAIR::Cache qw(
  load_graph
  load_cache
  graph_copy
  graph_subgraph
  graph_nodes
  graph_edges
  graph_successors
  graph_predecessors
  graph_neighbors
);
use FAIR::Graph  qw(overlay_sources);
use FAIR::Handle qw(is_valid_handle);

our @EXPORT_OK = qw(
  generate_html
  generate_html_from_files
  render_html_document
);

our $VERSION = '0.2.0';

Readonly my $THREE                      => 3;
Readonly my $FIVE                       => 5;
Readonly my $FIFTEEN                    => 15;
Readonly my $SUSPICIOUS_SCORE_THRESHOLD => 0.6;
Readonly my $NODE_SIZE_MULTIPLIER       => 1.5;
Readonly my $TEMPLATE_PATH =>
  File::Spec -> catfile(dirname(__FILE__), 'Visualization', 'template.html');
Readonly my $JSON_UNICODE_ESCAPE => q{\\} . 'u%04x';
Readonly my %ESCAPED_HTML_CHARACTERS => (
    q{&} => '&amp;',
    q{<} => '&lt;',
    q{>} => '&gt;',
    q{"} => '&quot;',
    q{'} => '&#39;',
);

my @html_options = (
    overlay                  => Optional [Maybe [OverlayReport]],
    output_file              => Optional [Maybe [Str]],
    show_only_main_relations => Optional [Maybe [Flag]],
    suspicious_calc          => Optional [Maybe [Flag]],
);

my $generate_html_check = signature(
    head  => [SocialGraphBundle, Username],
    named => [@html_options],
    bless => 0,
);

sub generate_html {
    my @arguments = @_;
    my ($social_graph, $main_user, $checked_opts) =
      $generate_html_check ->(@arguments);
    my %opts = %{$checked_opts};

    my $html_file = $opts{output_file};
    if (!$html_file) {
        if (!is_valid_handle($main_user)) {
            croak "Invalid Instagram handle: cannot name the page for it\n";
        }
        $html_file = "graph_${main_user}.html";
    }

    my $html = render_html_document($social_graph, $main_user, %opts);
    _write_html_file($html_file, $html);
    return $html_file;
}

my $render_html_document_check = signature(
    head  => [SocialGraphBundle, Username],
    named => [@html_options],
    bless => 0,
);

sub render_html_document {
    my @arguments = @_;
    my ($social_graph, $main_user, $checked_opts) =
      $render_html_document_check ->(@arguments);
    my %opts = %{$checked_opts};

    my $suspicious_calc = 0;
    if ($opts{suspicious_calc}) {
        $suspicious_calc = 1;
    }
    my $overlay                  = $opts{overlay};
    my $show_only_main_relations = 1;
    if ($overlay) {
        $show_only_main_relations = 0;
    }
    if (exists $opts{show_only_main_relations}) {
        $show_only_main_relations = 0;
        if ($opts{show_only_main_relations}) {
            $show_only_main_relations = 1;
        }
    }

    my $graph = $social_graph -> {graph};
    my $cache = $social_graph -> {cache} || {};
    my $subgraph =
      _select_subgraph($graph, $main_user, $show_only_main_relations,
        $suspicious_calc, $overlay);
    my @nodes_data = _build_nodes_data($subgraph, $cache, $main_user);
    my @links_data = _build_links_data($subgraph);

    my $graph_title = "Activity map for \@$main_user";
    if ($overlay) {
        $graph_title = 'Overlay of ' . join q{, },
          map { "\@$_" } @{$overlay -> {seeds}};
    }

    my $payload = {
        title           => $graph_title,
        main_user       => $main_user,
        generated_at    => localtime -> datetime,
        suspicious_calc => _json_boolean($suspicious_calc),
        risk_threshold  => $SUSPICIOUS_SCORE_THRESHOLD,
        file_base => _file_base($main_user, $overlay, $opts{output_file}),
        nodes     => \@nodes_data,
        links     => \@links_data,
        overlay   => scalar _overlay_payload($overlay),
    };

    return _fill_template($graph_title, $payload);
}

sub _select_subgraph {
    my ($graph, $main_user, $show_only_main_relations, $suspicious_calc,
        $is_overlay)
      = @_;
    if ($show_only_main_relations) {
        my %allowed = ($main_user => 1);
        for my $user (graph_predecessors($graph, $main_user)) {
            $allowed{$user} = 1;
        }
        for my $user (graph_successors($graph, $main_user)) {
            $allowed{$user} = 1;
        }
        return graph_subgraph($graph, [keys %allowed]);
    }
    if ($suspicious_calc && !$is_overlay) {
        my %allowed = ($main_user => 1);
        for my $user (graph_neighbors($graph, $main_user)) {
            $allowed{$user} = 1;
        }
        return graph_subgraph($graph, [keys %allowed]);
    }
    return graph_copy($graph);
}

sub _build_nodes_data {
    my ($subgraph, $cache, $main_user) = @_;
    my @nodes_data;
    for my $node (sort { $a cmp $b } graph_nodes($subgraph)) {
        push @nodes_data, _build_single_node_data($subgraph, $cache, $node);
    }
    if (!@nodes_data) {
        push @nodes_data,
          {
            id               => $main_user,
            full_name        => $cache -> {$main_user}{full_name} // q{},
            size             => 8,
            interaction_type => 'none',
            followers        => $cache -> {$main_user}{followers} // 0,
            following        => $cache -> {$main_user}{following} // 0,
            suspicious_score => 0,
            sources          => [],
          };
    }
    return @nodes_data;
}

sub _build_single_node_data {
    my ($subgraph, $cache, $node) = @_;
    my $profile    = $cache    -> {$node}        || {};
    my $attributes = $subgraph -> {nodes}{$node} || {};
    my $score      = $profile  -> {suspicious_score}{final_score} // 0;
    my $cache_meta = {};

    if (ref($profile -> {cache_meta}) eq 'HASH') {
        $cache_meta = $profile -> {cache_meta};
    }

    my @incoming_neighbors = graph_predecessors($subgraph, $node);
    my @outgoing_neighbors = graph_successors($subgraph, $node);
    my $interaction_type   = _interaction_type(
        scalar(@incoming_neighbors),
        scalar(@outgoing_neighbors),
    );

    my $full_name = $attributes -> {full_name} // $profile -> {full_name}
      // q{};
    my $count = $attributes -> {count} // 1;
    my $size  = $count * $NODE_SIZE_MULTIPLIER;
    if ($size < $THREE) {
        $size = $THREE;
    }
    if ($size > $FIFTEEN) {
        $size = $FIFTEEN;
    }

    return {
        id               => $node,
        full_name        => $full_name,
        size             => $size,
        interaction_type => $interaction_type,
        followers => $attributes -> {followers} // $profile -> {followers}
          // 0,
        following => $attributes -> {following} // $profile -> {following}
          // 0,
        suspicious_score  => $score,
        sources           => overlay_sources($subgraph, $node),
        profile_cached_at => $cache_meta -> {profile_cached_at} // q{},
        posts_cached_at   => $cache_meta -> {posts_cached_at}   // q{},
        cache_source      => $cache_meta -> {last_source}       // q{},
    };
}

sub _interaction_type {
    my ($incoming_count, $outgoing_count) = @_;
    if ($incoming_count && $outgoing_count) {
        return 'bidirectional';
    }
    if ($incoming_count) {
        return 'incoming';
    }
    if ($outgoing_count) {
        return 'outgoing';
    }
    return 'none';
}

sub _build_links_data {
    my ($subgraph) = @_;
    my @links_data;
    for my $edge (graph_edges($subgraph)) {
        my ($source, $target, $attributes) = @{$edge};
        my $interactions = $attributes -> {interactions};
        if (ref($interactions) ne 'ARRAY' || !@{$interactions}) {
            next;
        }
        my %types;
        for my $interaction (@{$interactions}) {
            my $type = $interaction -> {type} // 'unknown';
            $types{$type}++;
        }
        my @type_names    = sort keys %types;
        my $dominant_type = shift @type_names;
        for my $type (@type_names) {
            if ($types{$type} >= $types{$dominant_type}) {
                $dominant_type = $type;
            }
        }
        my $weight = $attributes -> {weight} // 1;
        if ($weight > $FIVE) {
            $weight = $FIVE;
        }
        push @links_data,
          {
            source            => $source,
            target            => $target,
            width             => $weight,
            type              => $dominant_type,
            types             => \%types,
            interaction_count => scalar @{$interactions},
            last_interaction  => _last_interaction($interactions),
          };
    }
    return @links_data;
}

sub _last_interaction {
    my ($interactions) = @_;
    my $last_interaction = q{};
    for my $interaction (@{$interactions}) {
        my $timestamp;
        for my $key (qw(timestamp created_at taken_at date)) {
            my $value = $interaction -> {$key};
            if (defined $value && $value ne q{}) {
                $timestamp = $value;
                last;
            }
        }
        if (!defined $timestamp) {
            next;
        }
        if ($last_interaction eq q{} || $timestamp gt $last_interaction) {
            $last_interaction = $timestamp;
        }
    }
    return $last_interaction;
}

sub _overlay_payload {
    my ($overlay) = @_;
    if (!$overlay) {
        return;
    }

    my @pairs;
    for my $pair (@{$overlay -> {pairs} || []}) {
        push @pairs,
          {
            left             => $pair -> {left},
            right            => $pair -> {right},
            has_connection   => _json_boolean($pair -> {has_connection}),
            is_direct        => _json_boolean($pair -> {is_direct}),
            path             => $pair -> {path} || [],
            path_length      => $pair -> {path_length} // 0,
            shared_neighbors => $pair -> {shared_neighbors} || [],
          };
    }

    my @bridges;
    for my $bridge (@{$overlay -> {bridges} || []}) {
        push @bridges,
          {
            id      => $bridge -> {id},
            sources => $bridge -> {sources},
            is_seed => _json_boolean($bridge -> {is_seed}),
            degree  => $bridge -> {degree} // 0,
          };
    }

    return {
        seeds            => $overlay -> {seeds},
        seed_node_counts => $overlay -> {seed_node_counts} || {},
        pairs            => \@pairs,
        bridges          => \@bridges,
    };
}

sub _file_base {
    my ($main_user, $overlay, $output_file) = @_;

    if (defined $output_file && $output_file ne q{}) {
        my $file_base = basename($output_file);
        $file_base =~ s/[.]html?\z//ixms;
        return $file_base;
    }
    if (!$overlay) {
        return "graph_${main_user}";
    }
    return 'graph_' . join '-vs-', @{$overlay -> {seeds}};
}

sub _fill_template {
    my ($graph_title, $payload) = @_;

    my $json  = _script_safe_json($payload);
    my $title = _html_escape($graph_title);

    my $html = _read_template();
    $html =~ s/__FAIR_TITLE__/$title/gxms;
    $html =~ s/__FAIR_DATA__/$json/xms;
    return $html;
}

sub _script_safe_json {
    my ($value) = @_;

    my $codec = JSON::PP -> new -> ascii;
    $codec -> canonical;
    $codec -> allow_nonref;
    my $json = $codec -> encode($value);
    $json =~ s/([<>&])/sprintf $JSON_UNICODE_ESCAPE, ord $1/egxms;
    return $json;
}

sub _html_escape {
    my ($text) = @_;

    my $escaped = $text;
    $escaped =~ s/([&<>"'])/$ESCAPED_HTML_CHARACTERS{$1}/gxms;
    return $escaped;
}

sub _read_template {
    open my $fh, '<:encoding(UTF-8)', $TEMPLATE_PATH
      or croak "Cannot read $TEMPLATE_PATH: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $content = <$fh>;
    close $fh or croak "Cannot close $TEMPLATE_PATH: $OS_ERROR";
    return $content;
}

sub _write_html_file {
    my ($html_file, $html) = @_;

    my $bytes = encode('UTF-8', $html);
    open my $fh, '>:raw', $html_file
      or croak "Cannot write $html_file: $OS_ERROR";
    my $written = print {$fh} $bytes;
    my $closed  = close $fh;
    if (!$written) {
        croak "Cannot write $html_file: $OS_ERROR";
    }
    if (!$closed) {
        croak "Cannot close $html_file: $OS_ERROR";
    }
    return;
}

sub _json_boolean {
    my ($value) = @_;
    if ($value) {
        return JSON::PP::true;
    }
    return JSON::PP::false;
}

my $generate_html_from_files_check = signature(
    head  => [FilePath, FilePath, Username],
    named => [@html_options],
    bless => 0,
);

sub generate_html_from_files {
    my @arguments = @_;
    my ($graph_path, $cache_path, $main_user, $checked_opts) =
      $generate_html_from_files_check ->(@arguments);
    my %opts = %{$checked_opts};

    my $graph = load_graph($graph_path);
    my $cache = load_cache($cache_path);

    my $social_graph = {
        graph => $graph,
        cache => $cache,
    };

    return generate_html($social_graph, $main_user, %opts);
}

1;
