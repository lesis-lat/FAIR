package FAIR::Component::Visualization::Render;

use strict;
use warnings;
use Getopt::Long qw(GetOptionsFromArray);
use Readonly;

use FAIR::Cache         qw(load_cache load_graph);
use FAIR::Graph         qw(build_overlay_report);
use FAIR::Visualization qw(generate_html);
use Type::Params        qw(signature);

use FAIR::Types qw(CliArguments);

our $VERSION = '0.0.2';

Readonly my $MINIMUM_OVERLAY_SEEDS => 2;

my $new_check = signature(method => 1, positional => [CliArguments]);

sub new {
    my @arguments = @_;
    my ($self, $message) = $new_check ->(@arguments);
    my ($cache_path, $graph_path, $output_file, $suspicious_calc, $username,
        @seeds);

    GetOptionsFromArray(
        $message,
        'cache-path=s'    => \$cache_path,
        'graph-path=s'    => \$graph_path,
        'output-file=s'   => \$output_file,
        'seed=s'          => \@seeds,
        'suspicious-calc' => \$suspicious_calc,
        'username=s'      => \$username,
    );

    if (!defined $cache_path || $cache_path eq q{}) {
        return 0;
    }
    if (!defined $graph_path || $graph_path eq q{}) {
        return 0;
    }
    if (!defined $output_file || $output_file eq q{}) {
        return 0;
    }
    if ((!defined $username || $username eq q{}) && @seeds) {
        $username = $seeds[0];
    }
    if (!defined $username || $username eq q{}) {
        return 0;
    }

    my $graph        = load_graph($graph_path);
    my $cache        = load_cache($cache_path);
    my $social_graph = {
        graph => $graph,
        cache => $cache,
    };
    my $overlay;
    my $suspicious_calc_flag = 0;

    if ($suspicious_calc) {
        $suspicious_calc_flag = 1;
    }

    if (scalar @seeds >= $MINIMUM_OVERLAY_SEEDS) {
        $overlay = build_overlay_report($graph, \@seeds);
    }

    return generate_html(
        $social_graph,
        $username,
        overlay         => $overlay,
        output_file     => $output_file,
        suspicious_calc => $suspicious_calc_flag,
    );
}

1;
