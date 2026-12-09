package FAIR::Network::Overlay;

use strict;
use warnings;
use File::Basename qw(basename);
use File::Glob     qw(bsd_glob);
use File::Spec;
use Getopt::Long qw(GetOptionsFromArray);
use Readonly;

use FAIR::Component::Graph::Connection;
use FAIR::Component::Graph::Merge;
use FAIR::Component::Graph::Score;
use FAIR::Component::Visualization::Render;
use FAIR::Cache   qw(load_graph);
use FAIR::Handle  qw(normalize_handle_list);
use FAIR::Storage qw(data_directory data_path);
use Type::Params  qw(signature);

use FAIR::Types qw(CliArguments);

our $VERSION = '0.0.2';

Readonly my $MINIMUM_SEEDS          => 2;
Readonly my $MAXIMUM_NAMED_SEEDS    => 3;
Readonly my $MAXIMUM_LISTED_BRIDGES => 10;
Readonly my $ALL_PROFILES_KEYWORD   => 'all';
Readonly my $ALL_PROFILES_FILE_BASE => 'graph_all-profiles';
Readonly my $SAVED_PROFILE_PATTERN =>
  qr/\Agraph_([[:alnum:]._]{1,30})[.]json\z/xms;

my $new_check = signature(method => 1, positional => [CliArguments]);

sub new {
    my @arguments = @_;
    my ($self, $message) = $new_check ->(@arguments);
    my ($cache_path, $output_file, $suspicious_calc, @overlay_arguments);
    my @result;

    $cache_path = data_path('cache.json');

    GetOptionsFromArray(
        $message,
        'overlay=s'       => \@overlay_arguments,
        'cache-path=s'    => \$cache_path,
        'output-file=s'   => \$output_file,
        'suspicious-calc' => \$suspicious_calc,
    );

    my $selection = _select_seeds(@overlay_arguments);
    if (exists $selection -> {error}) {
        return $selection -> {error};
    }
    my @seeds            = @{$selection -> {seeds}};
    my $use_all_profiles = $selection -> {use_all_profiles};

    my @seed_graph_paths = map { data_path("graph_${_}.json") } @seeds;
    my @missing_lines    = _missing_analysis_lines(@seeds);
    if (@missing_lines) {
        return @missing_lines;
    }

    my $file_base = _file_base(@seeds);
    if ($use_all_profiles) {
        $file_base = $ALL_PROFILES_FILE_BASE;
    }
    my $graph_path = data_path("${file_base}.json");
    if (!defined $output_file || $output_file eq q{}) {
        $output_file = data_path("${file_base}.html");
    }

    push @result,
        'Overlaying '
      . scalar(@seeds)
      . ' saved profiles: '
      . join(', ', @seeds) . "\n";

    my @merge_message = ('--graph-path' => $graph_path);
    for my $index (0 .. $#seeds) {
        push @merge_message,
          '--seed'            => $seeds[$index],
          '--seed-graph-path' => $seed_graph_paths[$index];
    }
    FAIR::Component::Graph::Merge -> new(\@merge_message);

    my @seed_flags = map { ('--seed' => $_) } @seeds;

    if ($suspicious_calc) {
        FAIR::Component::Graph::Score -> new(
            [
                '--cache-path' => $cache_path,
                '--graph-path' => $graph_path,
                map { ('--username' => $_) } @seeds,
            ]
        );
    }

    my $report = FAIR::Component::Graph::Connection -> new(
        ['--graph-path' => $graph_path, @seed_flags]);

    if ($report) {
        push @result, _report_lines($report);
    }

    my @render_message = (
        '--cache-path'  => $cache_path,
        '--graph-path'  => $graph_path,
        '--output-file' => $output_file,
        @seed_flags,
    );
    if ($suspicious_calc) {
        push @render_message, '--suspicious-calc';
    }

    my $html_file =
      FAIR::Component::Visualization::Render -> new(\@render_message);
    if (!$html_file) {
        push @result, "[WARN] Failed to generate HTML graph\n";
        return @result;
    }

    push @result, "[INFO] Overlay graph written to $html_file\n";
    return @result;
}

sub _select_seeds {
    my (@overlay_arguments) = @_;

    my @requested        = map  { split /,/xms } @overlay_arguments;
    my @keywords         = grep { _is_all_keyword($_) } @requested;
    my $use_all_profiles = scalar @keywords > 0;
    my $selection =
      normalize_handle_list(grep { !_is_all_keyword($_) } @requested);
    if (exists $selection -> {error}) {
        return {error => $selection -> {error}};
    }

    my @seeds = @{$selection -> {handles}};
    if ($use_all_profiles) {
        my %seen_seeds = map { ($_ => 1) } @seeds;
        push @seeds, grep { !$seen_seeds{$_} } _saved_profiles();
    }

    if (scalar @seeds < $MINIMUM_SEEDS) {
        if ($use_all_profiles) {
            return {error =>
                  "--overlay all found fewer than two saved analyses (graph_<handle>.json)\n"
            };
        }
        return {error => "--overlay needs at least two different profiles\n"};
    }

    return {seeds => \@seeds, use_all_profiles => $use_all_profiles};
}

sub _is_all_keyword {
    my ($argument) = @_;

    my $keyword = lc $argument;
    $keyword =~ s/\A\s+|\s+\z//gxms;
    return $keyword eq $ALL_PROFILES_KEYWORD;
}

sub _missing_analysis_lines {
    my (@seeds) = @_;
    my @lines;

    for my $seed (@seeds) {
        my $path = data_path("graph_${seed}.json");
        if (-e $path) {
            next;
        }
        push @lines,
          "[ERROR] No saved analysis for \@$seed (expected $path)\n";
        push @lines, "        Run first: perl fair.pl --username $seed\n";
    }

    return @lines;
}

sub _saved_profiles {
    my @profiles;

    my $pattern = File::Spec -> catfile(data_directory(), 'graph_*.json');
    for my $path (sort { $a cmp $b } bsd_glob($pattern)) {
        if (basename($path) !~ $SAVED_PROFILE_PATTERN) {
            next;
        }
        my $profile = $1;
        if (_is_legacy_overlay_name($profile)) {
            next;
        }
        if (_is_overlay_graph(load_graph($path))) {
            next;
        }
        push @profiles, $profile;
    }

    return @profiles;
}

sub _is_legacy_overlay_name {
    my ($profile) = @_;

    my @parts = split /_vs_/xms, $profile;
    if (scalar @parts < $MINIMUM_SEEDS) {
        return 0;
    }
    my @saved_parts = grep { -e data_path("graph_${_}.json") } @parts;
    return scalar @saved_parts == scalar @parts;
}

sub _is_overlay_graph {
    my ($graph) = @_;

    for my $attributes (values %{$graph -> {nodes}}) {
        if (exists $attributes -> {overlay_sources}) {
            return 1;
        }
    }

    return 0;
}

sub _file_base {
    my (@seeds) = @_;

    if (scalar @seeds <= $MAXIMUM_NAMED_SEEDS) {
        return 'graph_' . join '-vs-', @seeds;
    }

    my $other_count = scalar(@seeds) - 1;
    return "graph_overlay-$seeds[0]-plus-${other_count}";
}

sub _report_lines {
    my ($report) = @_;
    my @lines;

    for my $pair (@{$report -> {pairs}}) {
        my $label  = "\@$pair->{left} <-> \@$pair->{right}";
        my $shared = "$pair->{shared_count} shared neighbors";

        if (!$pair -> {has_connection}) {
            push @lines, "[INFO] $label: no connection | $shared\n";
            next;
        }

        my $path = join ' -> ', @{$pair -> {path}};
        my $kind = "$pair->{path_length} hops";
        if ($pair -> {is_direct}) {
            $kind = 'direct';
        }
        push @lines, "[INFO] $label: connected ($kind) $path | $shared\n";
    }

    my @bridges = @{$report -> {bridges}};
    push @lines,
      '[INFO] Accounts present in 2+ profile networks: '
      . scalar(@bridges) . "\n";

    my $listed = 0;
    for my $bridge (@bridges) {
        if ($listed >= $MAXIMUM_LISTED_BRIDGES) {
            last;
        }
        $listed = $listed + 1;
        push @lines,
          "[INFO]   $bridge->{id} ("
          . join(', ', @{$bridge -> {sources}}) . ")\n";
    }

    return @lines;
}

1;
